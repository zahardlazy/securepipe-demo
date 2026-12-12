"""Who is calling the join service.

The portal proxy forwards the caller's Backstage token. An operation started in the portal
arrives with a token signed by the scaffolder plugin (the scaffolder has already checked the
user's role) that carries the signed-in user. Anything else - no token, a user's own token
used directly against the proxy - is refused.
"""
import json
import threading
import time
import urllib.request

import jwt

_keys = {}
_lock = threading.Lock()
_last = 0.0


class Denied(Exception):
    pass


def _key(portal, kid):
    """Public key of the scaffolder plugin; refetched when the portal has rotated its keys."""
    global _last
    with _lock:
        if kid not in _keys and time.time() - _last > 2:
            _last = time.time()
            url = portal + "/api/scaffolder/.backstage/auth/v1/jwks.json"
            with urllib.request.urlopen(url, timeout=5) as res:
                for k in json.load(res)["keys"]:
                    _keys[k["kid"]] = jwt.PyJWK(k).key
        return _keys.get(kid)


def caller(header, portal):
    """Entity ref of the signed-in user, for example user:default/dev1."""
    if not header.lower().startswith("bearer "):
        raise Denied("sign in to the portal first")
    token = header[7:].strip()
    try:
        head = jwt.get_unverified_header(token)
        if head.get("typ") != "vnd.backstage.plugin":
            raise Denied("start this operation from the portal, direct calls are not allowed")
        key = _key(portal, head.get("kid"))
        if key is None:
            raise Denied("unknown signing key")
        claims = jwt.decode(token, key, algorithms=["ES256"], audience="proxy",
                            options={"require": ["exp", "sub", "aud"]})
        if claims["sub"] != "scaffolder" or not claims.get("obo"):
            raise Denied("no signed-in user on this request")
        # obo is the user's own token; the signature above covers it
        user = jwt.decode(claims["obo"], options={"verify_signature": False}).get("sub", "")
    except (jwt.PyJWTError, OSError, ValueError, KeyError) as exc:
        raise Denied(f"invalid portal token ({type(exc).__name__})") from exc
    if not user.startswith("user:"):
        raise Denied("no signed-in user on this request")
    return user
