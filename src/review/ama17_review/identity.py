"""Signed-in user and the role they act as (design doc 5.4; 04 D-48, D-86 (b)(h)).

App Service sets, after the Entra ID sign-in, X-MS-CLIENT-PRINCIPAL-ID (object ID), X-MS-CLIENT-PRINCIPAL-NAME (UPN) and
X-MS-CLIENT-PRINCIPAL (Base64 JSON of the token claims) and strips them from incoming requests, so the browser cannot
forge them. The roles are the token's app roles (the claims of type `role_typ`); only the seven roles of the permission
table count. App Service does not check the roles, so this module does.

Without the demo role switch (AMA17_ROLE_SWITCH not "true"), the user must hold exactly one of the seven roles: two or
more is refused (no union of permissions). With it, the user acts as one role at a time, chosen from the roles in the
token and kept in a cookie that is checked against the token on every request, so editing the cookie adds nothing."""

import base64
import binascii
import json
import os
import re
from dataclasses import dataclass

GUID = re.compile(r"^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$")
ID_HEADER = "x-ms-client-principal-id"
NAME_HEADER = "x-ms-client-principal-name"
PRINCIPAL_HEADER = "x-ms-client-principal"
ROLE_COOKIE = "ama17_role"
ROLE_CLAIM_TYPES = ("roles", "http://schemas.microsoft.com/ws/2008/06/identity/claims/role")
NOT_SIGNED_IN, NO_ROLE, MANY_ROLES = "not signed in", "no role for this user", "more than one role"


def role_switch_enabled(env=os.environ) -> bool:
    return env.get("AMA17_ROLE_SWITCH", "").strip().lower() == "true"


@dataclass(frozen=True)
class Principal:
    object_id: str
    upn: str
    roles: frozenset[str]  # the seven-role subset of the token's app roles
    acting: str | None  # the role this request acts as; None until chosen (role switch only)
    switch: bool

    def operator(self, page: str) -> dict:
        """C6 operator: the person (D-48), the acting role, the page and whether the role switch was on (D-86 (f))."""
        return {"objectId": self.object_id, "upn": self.upn, "actingRole": self.acting, "page": page,
                "roleSwitch": self.switch}


def token_roles(headers, known) -> frozenset[str]:
    """App roles from X-MS-CLIENT-PRINCIPAL, limited to the known roles. A missing or malformed header gives none."""
    raw = (headers.get(PRINCIPAL_HEADER) or "").strip()
    if not raw:
        return frozenset()
    try:
        data = json.loads(base64.b64decode(raw + "=" * (-len(raw) % 4)))
    except (binascii.Error, ValueError, UnicodeDecodeError):
        return frozenset()
    if not isinstance(data, dict) or not isinstance(data.get("claims"), list):
        return frozenset()
    types = {data.get("role_typ") or "roles", *ROLE_CLAIM_TYPES}
    values = {c.get("val") for c in data["claims"] if isinstance(c, dict) and c.get("typ") in types}
    return frozenset(v for v in values if isinstance(v, str) and v in known)


def principal(headers, cookies, known, switch: bool) -> tuple[Principal | None, str]:
    """(principal, problem). No Easy Auth headers: not signed in. None of the seven roles: no role. Without the switch,
    two or more roles: refused."""
    object_id = (headers.get(ID_HEADER) or "").strip()
    upn = (headers.get(NAME_HEADER) or "").strip()
    if not object_id or not upn or not GUID.match(object_id):
        return None, NOT_SIGNED_IN
    roles = token_roles(headers, known)
    if not roles:
        return None, NO_ROLE
    if switch:
        chosen = (cookies.get(ROLE_COOKIE) or "").strip()
        acting = chosen if chosen in roles else None
    elif len(roles) > 1:
        return None, MANY_ROLES
    else:
        (acting,) = roles
    return Principal(object_id.lower(), upn, roles, acting, switch), ""


def principal_header(roles, auth_typ: str = "aad") -> str:
    """X-MS-CLIENT-PRINCIPAL for the given roles, as App Service builds it (local preview and unit tests only)."""
    claims = [{"typ": "roles", "val": r} for r in roles]
    body = {"auth_typ": auth_typ, "claims": claims, "name_typ": "name", "role_typ": "roles"}
    return base64.b64encode(json.dumps(body).encode()).decode()
