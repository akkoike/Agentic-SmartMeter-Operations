"""Avatars and voices a visitor may choose on the screen. The server only accepts IDs from these lists.

Full-body avatars: https://learn.microsoft.com/azure/ai-services/speech-service/text-to-speech-avatar/standard-avatars
(Jeff and the Lisa graceful/technical styles are retired in December 2026, so they are not offered.)
Photo avatars use the vasa-1 base model.
"""

from __future__ import annotations

from dataclasses import dataclass


@dataclass(frozen=True)
class AvatarOption:
    id: str
    label: str
    character: str
    style: str | None = None
    photo: bool = False


@dataclass(frozen=True)
class VoiceOption:
    id: str
    label: str


AVATARS: tuple[AvatarOption, ...] = (
    AvatarOption("max-business", "Max (business)", "max", "business"),
    AvatarOption("max-casual", "Max (casual)", "max", "casual"),
    AvatarOption("harry-business", "Harry (business)", "harry", "business"),
    AvatarOption("harry-casual", "Harry (casual)", "harry", "casual"),
    AvatarOption("lisa-casual-sitting", "Lisa (casual, sitting)", "lisa", "casual-sitting"),
    AvatarOption("meg-business", "Meg (business)", "meg", "business"),
    AvatarOption("meg-casual", "Meg (casual)", "meg", "casual"),
    AvatarOption("lori-formal", "Lori (formal)", "lori", "formal"),
    AvatarOption("photo-sakura", "Sakura (photo)", "sakura", photo=True),
    AvatarOption("photo-ren", "Ren (photo)", "ren", photo=True),
    AvatarOption("photo-rahul", "Rahul (photo)", "rahul", photo=True),
    AvatarOption("photo-riya", "Riya (photo)", "riya", photo=True),
)

VOICES: tuple[VoiceOption, ...] = (
    VoiceOption("en-US-BrianMultilingualNeural", "Brian (male, multilingual)"),
    VoiceOption("en-US-AndrewMultilingualNeural", "Andrew (male, multilingual)"),
    VoiceOption("en-US-AvaMultilingualNeural", "Ava (female, multilingual)"),
    VoiceOption("en-US-EmmaMultilingualNeural", "Emma (female, multilingual)"),
    VoiceOption("ja-JP-KeitaNeural", "Keita (male, Japanese)"),
    VoiceOption("ja-JP-NanamiNeural", "Nanami (female, Japanese)"),
)

DEFAULT_AVATAR = "lisa-casual-sitting"
DEFAULT_VOICE = "en-US-AvaMultilingualNeural"

_AVATARS = {a.id: a for a in AVATARS}
_VOICES = {v.id: v for v in VOICES}


def find_avatar(avatar_id: str) -> AvatarOption:
    if avatar_id not in _AVATARS:
        raise ValueError(f"unknown avatar: {avatar_id!r}")
    return _AVATARS[avatar_id]


def find_voice(voice_id: str) -> VoiceOption:
    if voice_id not in _VOICES:
        raise ValueError(f"unknown voice: {voice_id!r}")
    return _VOICES[voice_id]


def options(default_avatar: str = DEFAULT_AVATAR, default_voice: str = DEFAULT_VOICE) -> dict[str, object]:
    return {
        "avatars": [{"id": a.id, "label": a.label} for a in AVATARS],
        "voices": [{"id": v.id, "label": v.label} for v in VOICES],
        "defaultAvatar": find_avatar(default_avatar).id,
        "defaultVoice": find_voice(default_voice).id,
    }
