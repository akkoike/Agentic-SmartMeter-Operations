"""Bridges one browser WebSocket to one Voice Live session with a real-time avatar.

Audio from the browser goes to Voice Live over this server; the avatar's video and voice go from Azure
to the browser directly over WebRTC. The server answers the `search_project_docs` tool with a retriever
(Azure AI Search in Azure, the local keyword index for local development).
"""

from __future__ import annotations

import asyncio
import json
import logging
import time
from dataclasses import dataclass
from typing import Any, Awaitable, Callable

from azure.ai.voicelive.aio import connect
from azure.ai.voicelive.models import (
    AudioEchoCancellation,
    AudioInputTranscriptionOptions,
    AudioNoiseReduction,
    AvatarConfig,
    AzureSemanticVadMultilingual,
    AzureStandardVoice,
    ClientEventSessionAvatarConnect,
    FunctionCallOutputItem,
    FunctionTool,
    InputAudioFormat,
    Modality,
    OutputAudioFormat,
    RequestSession,
    ServerEventType,
    ToolChoiceLiteral,
    VideoCrop,
    VideoParams,
    VideoResolution,
)

from catalog import AvatarOption
from knowledge import Chunk

logger = logging.getLogger("avatar_qa.session")

SEARCH_TOOL = "search_project_docs"
MAX_TOOL_RESULT_CHARS = 6000
SESSION_UPDATE_TIMEOUT_S = 20.0

SendFn = Callable[[dict[str, Any]], Awaitable[None]]
Retriever = Callable[[str], Awaitable[list[Chunk]]]


@dataclass(frozen=True)
class SessionSettings:
    endpoint: str
    model: str
    transcription_model: str
    transcription_language: str
    instructions: str


def build_avatar_config(avatar: AvatarOption) -> AvatarConfig:
    if avatar.photo:
        # Photo avatars are a talking head generated from one image; they take no crop.
        return AvatarConfig(
            avatar_type="photo-avatar",
            model="vasa-1",
            character=avatar.character,
            video=VideoParams(codec="h264", bitrate=500_000, resolution=VideoResolution(width=1920, height=1080)),
        )
    return AvatarConfig(
        character=avatar.character,
        style=avatar.style,
        video=VideoParams(
            codec="h264",
            bitrate=1_000_000,
            resolution=VideoResolution(width=1920, height=1080),
            crop=VideoCrop(top_left=[560, 0], bottom_right=[1360, 1080]),
        ),
    )


def error_code(message: str) -> str:
    """Classifies Voice Live errors for the screen. 'avatar_busy' means no free avatar capacity right now
    (the avatar service answers "resource exhausted"); the screen waits and retries."""
    return "avatar_busy" if "resource exhausted" in message.lower() else "error"


def parse_query(arguments: str) -> str:
    try:
        return str(json.loads(arguments or "{}").get("query", "")).strip()
    except (json.JSONDecodeError, AttributeError):
        return ""


def format_results(chunks: list[Chunk]) -> tuple[dict[str, Any], list[dict[str, str]]]:
    results: list[dict[str, str]] = []
    used = 0
    for chunk in chunks:
        text = chunk.text[: max(0, MAX_TOOL_RESULT_CHARS - used)]
        if not text:
            break
        used += len(text)
        results.append({"source": chunk.source, "section": chunk.heading, "text": text})
    sources = [{"source": r["source"], "section": r["section"]} for r in results]
    return {"results": results}, sources


async def run_search_tool(retriever: Retriever, arguments: str) -> tuple[dict[str, Any], list[dict[str, str]]]:
    query = parse_query(arguments)
    if not query:
        return {"error": "query is required"}, []
    try:
        chunks = await retriever(query)
    except Exception:
        logger.exception("search failed")
        return {"error": "The document search is unavailable. Tell the visitor and do not guess."}, []
    return format_results(chunks)


class VoiceSession:
    def __init__(
        self,
        settings: SessionSettings,
        credential: Any,
        retriever: Retriever,
        send: SendFn,
        avatar: AvatarOption,
        voice: str,
    ) -> None:
        self.settings = settings
        self.credential = credential
        self.retriever = retriever
        self.send = send
        self.avatar = avatar
        self.voice = voice
        self.connection: Any = None
        self._ready = asyncio.Event()
        self._pending_calls: list[tuple[str, str, str]] = []
        self._greeted = False

    def _session_config(self) -> RequestSession:
        s = self.settings
        avatar = build_avatar_config(self.avatar)
        search_tool = FunctionTool(
            name=SEARCH_TOOL,
            description=(
                "Search the AMA-17 project documents (README, Q&A, design deliverables, app guides). "
                "Use it before answering any question about the project."
            ),
            parameters={
                "type": "object",
                "properties": {
                    "query": {
                        "type": "string",
                        "description": "Short keyword query. Include Japanese and English keywords when possible.",
                    }
                },
                "required": ["query"],
            },
        )
        return RequestSession(
            modalities=[Modality.TEXT, Modality.AUDIO],
            instructions=s.instructions,
            voice=AzureStandardVoice(name=self.voice),
            avatar=avatar,
            input_audio_format=InputAudioFormat.PCM16,
            output_audio_format=OutputAudioFormat.PCM16,
            input_audio_transcription=AudioInputTranscriptionOptions(
                model=s.transcription_model,
                language=s.transcription_language or None,
            ),
            input_audio_noise_reduction=AudioNoiseReduction(type="azure_deep_noise_suppression"),
            input_audio_echo_cancellation=AudioEchoCancellation(type="server_echo_cancellation"),
            # azure-speech transcription requires an Azure semantic VAD; the multilingual one handles ja and en.
            turn_detection=AzureSemanticVadMultilingual(
                threshold=0.5,
                prefix_padding_ms=300,
                silence_duration_ms=600,
                remove_filler_words=True,
                interrupt_response=True,
            ),
            tools=[search_tool],
            tool_choice=ToolChoiceLiteral.AUTO,
        )

    async def run(self) -> None:
        started = time.monotonic()
        try:
            async with connect(
                endpoint=self.settings.endpoint,
                credential=self.credential,
                model=self.settings.model,
            ) as connection:
                self.connection = connection
                await connection.session.update(session=self._session_config())
                logger.info("session.update sent model=%s", self.settings.model)
                async for event in connection:
                    await self._handle(event)
        except asyncio.CancelledError:
            raise
        except Exception as exc:
            logger.exception("Voice Live session failed")
            await self.send({"type": "error", "message": f"{type(exc).__name__}: {exc}"})
        finally:
            self.connection = None
            logger.info("session closed after %.1fs", time.monotonic() - started)
            await self.send({"type": "session_closed"})

    async def wait_ready(self) -> None:
        await asyncio.wait_for(self._ready.wait(), timeout=SESSION_UPDATE_TIMEOUT_S)

    async def _handle(self, event: Any) -> None:
        etype = event.type
        if etype == ServerEventType.SESSION_UPDATED:
            if not self._ready.is_set():
                ice = []
                avatar = getattr(event.session, "avatar", None)
                for server in getattr(avatar, "ice_servers", None) or []:
                    entry: dict[str, Any] = {"urls": server.urls}
                    if server.username:
                        entry["username"] = server.username
                    if server.credential:
                        entry["credential"] = server.credential
                    ice.append(entry)
                self._ready.set()
                await self.send({"type": "session_ready", "iceServers": ice})
        elif etype == ServerEventType.SESSION_AVATAR_CONNECTING:
            await self.send({"type": "avatar_answer", "serverSdp": event.server_sdp})
            if not self._greeted:
                self._greeted = True
                await self.connection.response.create()
                logger.info("greeting requested")
        elif etype == ServerEventType.INPUT_AUDIO_BUFFER_SPEECH_STARTED:
            logger.info("visitor speech started")
            await self.send({"type": "speech_started"})
        elif etype == ServerEventType.CONVERSATION_ITEM_INPUT_AUDIO_TRANSCRIPTION_COMPLETED:
            if event.transcript:
                await self.send({"type": "transcript", "role": "user", "text": event.transcript})
        elif etype == ServerEventType.RESPONSE_AUDIO_TRANSCRIPT_DONE:
            if event.transcript:
                # Length only: the conversation text stays out of the logs.
                logger.info("avatar answer spoken (%d characters)", len(event.transcript))
                await self.send({"type": "transcript", "role": "assistant", "text": event.transcript})
        elif etype == ServerEventType.RESPONSE_FUNCTION_CALL_ARGUMENTS_DONE:
            self._pending_calls.append((event.call_id, event.name, event.arguments))
        elif etype == ServerEventType.RESPONSE_DONE:
            logger.info("response done status=%s", getattr(getattr(event, "response", None), "status", None))
            await self._run_pending_calls()
        elif etype == ServerEventType.ERROR:
            message = getattr(getattr(event, "error", None), "message", None) or str(event)
            logger.error("Voice Live error: %s", message)
            await self.send({"type": "error", "code": error_code(message), "message": message})

    async def _run_pending_calls(self) -> None:
        if not self._pending_calls:
            return
        calls, self._pending_calls = self._pending_calls, []
        for call_id, name, arguments in calls:
            if name == SEARCH_TOOL:
                result, sources = await run_search_tool(self.retriever, arguments)
                logger.info("tool %s returned %d results", name, len(sources))
                await self.send({"type": "sources", "items": sources})
            else:
                result = {"error": f"unknown tool {name}"}
            await self.connection.conversation.item.create(
                item=FunctionCallOutputItem(call_id=call_id, output=json.dumps(result, ensure_ascii=False))
            )
        await self.connection.response.create()

    async def send_audio(self, audio_b64: str) -> None:
        if self.connection and self._ready.is_set():
            await self.connection.input_audio_buffer.append(audio=audio_b64)

    async def connect_avatar(self, client_sdp: str) -> None:
        if self.connection:
            await self.connection.send(ClientEventSessionAvatarConnect(client_sdp=client_sdp))

    async def interrupt(self) -> None:
        if self.connection:
            await self.connection.response.cancel()
