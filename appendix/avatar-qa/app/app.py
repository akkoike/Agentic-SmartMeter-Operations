"""Web server for the avatar Q&A agent (appendix).

Local development: runs on 127.0.0.1 and answers from the local keyword index of the repository's documents.
Azure (Container Apps): runs behind built-in authentication (Microsoft Entra ID) and answers from Azure AI Search.
Authentication to Azure always uses Microsoft Entra ID (DefaultAzureCredential: az login locally, the
user-assigned managed identity in Azure); the Foundry and Search resources have key-based authentication disabled.
"""

from __future__ import annotations

import asyncio
import json
import logging
import os
from contextlib import asynccontextmanager
from pathlib import Path
from urllib.parse import urlsplit

import uvicorn
from azure.identity.aio import DefaultAzureCredential
from dotenv import load_dotenv
from fastapi import FastAPI, WebSocket, WebSocketDisconnect
from fastapi.staticfiles import StaticFiles

import catalog
from knowledge import KnowledgeIndex
from voice_session import SessionSettings, VoiceSession

APP_DIR = Path(__file__).resolve().parent

load_dotenv(APP_DIR / ".env")
logging.basicConfig(level=logging.INFO, format="%(asctime)s %(levelname)s %(name)s %(message)s")
logging.getLogger("azure").setLevel(logging.WARNING)
logger = logging.getLogger("avatar_qa")


def load_settings() -> SessionSettings:
    endpoint = os.getenv("AZURE_VOICELIVE_ENDPOINT", "").strip()
    if not endpoint:
        raise RuntimeError("AZURE_VOICELIVE_ENDPOINT is not set. Run infra/scripts/2-deploy.ps1 or set it in app/.env.")
    return SessionSettings(
        endpoint=endpoint,
        model=os.getenv("VOICELIVE_MODEL", "gpt-realtime-regional"),
        transcription_model=os.getenv("VOICELIVE_TRANSCRIPTION_MODEL", "azure-speech"),
        transcription_language=os.getenv("VOICELIVE_TRANSCRIPTION_LANGUAGE", "en,ja"),
        instructions=(APP_DIR / "instructions.md").read_text(encoding="utf-8"),
    )


def screen_options() -> dict[str, object]:
    return catalog.options(
        os.getenv("AVATAR_DEFAULT", catalog.DEFAULT_AVATAR),
        os.getenv("VOICELIVE_VOICE", catalog.DEFAULT_VOICE),
    )


def is_same_origin(origin: str | None, host: str | None) -> bool:
    """Blocks cross-site WebSocket hijacking: the page that opens the socket must be served by this host."""
    if not origin or not host:
        return False
    parts = urlsplit(origin)
    return parts.scheme in ("http", "https") and parts.netloc.lower() == host.lower()


@asynccontextmanager
async def lifespan(app: FastAPI):
    app.state.settings = load_settings()
    app.state.options = screen_options()
    credential = DefaultAzureCredential(exclude_interactive_browser_credential=True)
    app.state.credential = credential
    search_endpoint = os.getenv("AZURE_SEARCH_ENDPOINT", "").strip()
    if search_endpoint:
        from search_backend import AzureSearchRetriever

        retriever = AzureSearchRetriever(search_endpoint, os.getenv("AZURE_SEARCH_INDEX", "avatar-qa-docs"), credential)
        app.state.retriever = retriever
        app.state.backend = "azure-ai-search"
    else:
        index = KnowledgeIndex.from_sources(APP_DIR.parents[2], APP_DIR)

        async def local_search(query: str, top_k: int = 4):
            return index.search(query, top_k)

        retriever = None
        app.state.retriever = local_search
        app.state.backend = f"local ({len(index.chunks)} chunks)"
    logger.info("knowledge backend: %s", app.state.backend)
    yield
    if retriever:
        await retriever.close()
    await credential.close()


app = FastAPI(title="AMA-17 avatar Q&A", lifespan=lifespan)


@app.get("/health")
async def health() -> dict[str, object]:
    return {"status": "ok"}


@app.get("/api/options")
async def avatar_options() -> dict[str, object]:
    return app.state.options


@app.websocket("/ws")
async def ws_endpoint(websocket: WebSocket) -> None:
    if not is_same_origin(websocket.headers.get("origin"), websocket.headers.get("host")):
        await websocket.close(code=1008)
        return
    await websocket.accept()

    async def send(message: dict) -> None:
        try:
            await websocket.send_text(json.dumps(message, ensure_ascii=False))
        except Exception:
            logger.debug("browser socket already closed")

    session: VoiceSession | None = None
    task: asyncio.Task | None = None
    try:
        while True:
            message = json.loads(await websocket.receive_text())
            kind = message.get("type")
            if kind == "start" and task is None:
                try:
                    avatar = catalog.find_avatar(str(message.get("avatar", app.state.options["defaultAvatar"])))
                    voice = catalog.find_voice(str(message.get("voice", app.state.options["defaultVoice"]))).id
                except ValueError as exc:
                    await send({"type": "error", "message": str(exc)})
                    continue
                session = VoiceSession(
                    app.state.settings, app.state.credential, app.state.retriever, send, avatar, voice
                )
                logger.info("session start avatar=%s voice=%s", avatar.id, voice)
                task = asyncio.create_task(session.run())
            elif kind == "stop":
                break
            elif session is None:
                continue
            elif kind == "audio":
                await session.send_audio(message.get("data", ""))
            elif kind == "avatar_offer":
                await session.connect_avatar(message.get("clientSdp", ""))
            elif kind == "interrupt":
                await session.interrupt()
    except WebSocketDisconnect:
        pass
    finally:
        if task:
            task.cancel()
            await asyncio.gather(task, return_exceptions=True)


app.mount("/", StaticFiles(directory=APP_DIR / "static", html=True), name="static")


if __name__ == "__main__":
    uvicorn.run(
        app,
        host=os.getenv("AVATAR_QA_HOST", "127.0.0.1"),
        port=int(os.getenv("AVATAR_QA_PORT", "8765")),
        log_level="info",
        proxy_headers=True,
    )
