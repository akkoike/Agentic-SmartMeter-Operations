import sys
from pathlib import Path

import pytest

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "app"))

import catalog  # noqa: E402
from voice_session import build_avatar_config, error_code  # noqa: E402


@pytest.mark.parametrize("bad", ["", "jeff-business", "lisa-graceful-sitting", "../max", "MAX-BUSINESS"])
def test_unknown_avatar_is_rejected(bad):
    with pytest.raises(ValueError):
        catalog.find_avatar(bad)


@pytest.mark.parametrize("bad", ["", "en-US-JennyNeural", "<script>"])
def test_unknown_voice_is_rejected(bad):
    with pytest.raises(ValueError):
        catalog.find_voice(bad)


def test_default_must_be_in_the_catalog():
    with pytest.raises(ValueError):
        catalog.options(default_avatar="jeff-business")
    assert catalog.options()["defaultAvatar"] == "lisa-casual-sitting"
    assert catalog.options()["defaultVoice"] == "en-US-AvaMultilingualNeural"


def test_photo_avatar_uses_the_photo_model_without_crop():
    config = build_avatar_config(catalog.find_avatar("photo-sakura")).as_dict()
    assert config["type"] == "photo-avatar" and config["model"] == "vasa-1"
    assert config["character"] == "sakura" and "crop" not in config["video"]


@pytest.mark.parametrize(
    ("message", "code"),
    [
        ("Avatar connection failed: Failed to connect to avatar service: resource exhausted", "avatar_busy"),
        ("RESOURCE EXHAUSTED", "avatar_busy"),
        ("Avatar with character [harry] and style [None] not found.", "error"),
        ("", "error"),
    ],
)
def test_avatar_capacity_errors_are_marked_for_retry(message, code):
    assert error_code(message) == code


def test_full_body_avatar_keeps_style_and_crop():
    config = build_avatar_config(catalog.find_avatar("max-business")).as_dict()
    assert "type" not in config
    assert (config["character"], config["style"]) == ("max", "business")
    assert "crop" in config["video"]
