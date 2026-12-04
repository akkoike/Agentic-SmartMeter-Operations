"""HTTPS sender of the mock HES/MDMS to the APIM inbound API (spec 7.1, F-301).

Credentials are read at run time from the mock-side Key Vault with the mock-side managed identity: the client
certificate (CN=MOCK-HES-JW, a password-less PKCS#12 stored as a base64 secret; 04 D-52) and the APIM subscription key.
Nothing is baked into the code, the image or a settings file. The private key only exists in memory and, for the
instant ssl needs a file, in a private temporary directory that is removed right away.
"""

import base64
import os
import random
import ssl
import tempfile
import time
import urllib.error
import urllib.request
from dataclasses import dataclass
from typing import Callable

RETRY_STATUSES = {408, 429, 500, 502, 503, 504}
Transport = Callable[[str, bytes, dict], int]  # (url, body, headers) -> HTTP status; raises OSError on network errors


@dataclass
class SendOutcome:
    status: int | None  # None: no HTTP response (network error) on the last attempt
    attempts: int
    error: str = ""

    @property
    def accepted(self) -> bool:
        return self.status == 202


class HttpSender:
    """POSTs XML with exponential backoff: up to `max_retries` resends on 408/429/5xx or network errors."""

    def __init__(self, base_url: str, subscription_key: str, transport: Transport, max_retries: int = 5,
                 base_delay: float = 1.0, max_delay: float = 30.0, sleep: Callable[[float], None] = time.sleep):
        self.base_url = base_url.rstrip("/")
        self._key = subscription_key
        self._transport = transport
        self.max_retries = max_retries
        self.base_delay = base_delay
        self.max_delay = max_delay
        self._sleep = sleep

    def send(self, path: str, body: bytes, request_id: str) -> SendOutcome:
        headers = {"Content-Type": "application/xml", "X-Request-Id": request_id, "Ocp-Apim-Subscription-Key": self._key}
        url = f"{self.base_url}/{path.lstrip('/')}"
        status, error = None, ""
        for attempt in range(self.max_retries + 1):
            try:
                status, error = self._transport(url, body, headers), ""
            except OSError as exc:  # URLError, timeouts and connection resets are OSError
                status, error = None, type(exc).__name__
            if status is not None and status not in RETRY_STATUSES:
                return SendOutcome(status, attempt + 1)
            if attempt < self.max_retries:
                delay = min(self.max_delay, self.base_delay * 2 ** attempt)
                self._sleep(delay * (0.5 + random.random() / 2))
        return SendOutcome(status, self.max_retries + 1, error)


def urllib_transport(context: ssl.SSLContext, timeout: float = 30.0) -> Transport:
    opener = urllib.request.build_opener(urllib.request.HTTPSHandler(context=context))

    def post(url: str, body: bytes, headers: dict) -> int:
        request = urllib.request.Request(url, data=body, headers=headers, method="POST")
        try:
            with opener.open(request, timeout=timeout) as response:
                return response.status
        except urllib.error.HTTPError as exc:
            return exc.code

    return post


Request = Callable[[str, str, bytes | None, dict], tuple[int, dict, bytes]]  # (method, url, body, headers)


def urllib_request(context: ssl.SSLContext, timeout: float = 30.0) -> Request:
    """Generic HTTPS call returning (status, headers, body); used by the proposal pull (I-05, I-06)."""
    opener = urllib.request.build_opener(urllib.request.HTTPSHandler(context=context))

    def call(method: str, url: str, body: bytes | None, headers: dict) -> tuple[int, dict, bytes]:
        request = urllib.request.Request(url, data=body, headers=headers, method=method)
        try:
            with opener.open(request, timeout=timeout) as response:
                return response.status, dict(response.headers), response.read()
        except urllib.error.HTTPError as exc:
            return exc.code, dict(exc.headers or {}), exc.read() or b""

    return call


def secret_client(vault_url: str, credential=None):
    from azure.identity import DefaultAzureCredential  # imported lazily: unit tests use a fake client
    from azure.keyvault.secrets import SecretClient

    return SecretClient(vault_url=vault_url, credential=credential or DefaultAzureCredential())


def client_ssl_context(secrets, certificate_secret: str) -> ssl.SSLContext:
    """TLS context that presents the client certificate read from Key Vault (`secrets` has get_secret(name).value)."""
    from cryptography.hazmat.primitives.serialization import Encoding, NoEncryption, PrivateFormat, pkcs12

    pfx = base64.b64decode(secrets.get_secret(certificate_secret).value)
    key, cert, chain = pkcs12.load_key_and_certificates(pfx, None)
    if key is None or cert is None:
        raise ValueError(f"secret {certificate_secret} has no private key or certificate")
    pem = key.private_bytes(Encoding.PEM, PrivateFormat.PKCS8, NoEncryption()) + cert.public_bytes(Encoding.PEM)
    pem += b"".join(c.public_bytes(Encoding.PEM) for c in chain or [])
    context = ssl.create_default_context()
    with tempfile.TemporaryDirectory(prefix="ama17-") as folder:
        path = os.path.join(folder, "client.pem")
        fd = os.open(path, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600)
        with os.fdopen(fd, "wb") as f:
            f.write(pem)
        context.load_cert_chain(path)
    return context


def sender_from_key_vault(base_url: str, vault_url: str, certificate_secret: str, key_secret: str,
                          secrets=None) -> HttpSender:
    secrets = secrets or secret_client(vault_url)
    context = client_ssl_context(secrets, certificate_secret)
    return HttpSender(base_url, secrets.get_secret(key_secret).value, urllib_transport(context))


def request_from_key_vault(vault_url: str, certificate_secret: str, key_secret: str, secrets=None) -> tuple[Request, str]:
    """(HTTPS call with the client certificate, APIM subscription key) for the proposal API."""
    secrets = secrets or secret_client(vault_url)
    return urllib_request(client_ssl_context(secrets, certificate_secret)), secrets.get_secret(key_secret).value
