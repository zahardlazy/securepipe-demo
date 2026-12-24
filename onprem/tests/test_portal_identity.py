#!/usr/bin/env python3
"""The join service accepts only operations the portal runs for a signed-in user."""
import sys
import time
import unittest
from pathlib import Path

import jwt
from cryptography.hazmat.primitives.asymmetric import ec

sys.path.insert(0, str(Path(__file__).resolve().parent.parent / "portal"))
import portal_identity as pi  # noqa: E402

KEY, OTHER = (ec.generate_private_key(ec.SECP256R1()) for _ in range(2))
PORTAL = "http://127.0.0.1:9"  # nothing listens: an unknown key can never be fetched


def token(key=KEY, kid="k1", typ="vnd.backstage.plugin", sub="scaffolder", aud="proxy", exp=60, obo="user:default/dev1"):
    claims = {"sub": sub, "aud": aud, "exp": int(time.time()) + exp}
    if obo:
        claims["obo"] = jwt.encode({"sub": obo}, OTHER, algorithm="ES256")
    return "Bearer " + jwt.encode(claims, key, algorithm="ES256", headers={"kid": kid, "typ": typ})


class Identity(unittest.TestCase):
    def setUp(self):
        pi._keys.clear()
        pi._keys["k1"] = KEY.public_key()

    def denied(self, header):
        with self.assertRaises(pi.Denied):
            pi.caller(header, PORTAL)

    def test_operation_of_signed_in_user(self):
        self.assertEqual(pi.caller(token(), PORTAL), "user:default/dev1")

    def test_refused(self):
        for name, header in {
            "no token": "", "garbage": "Bearer abc",
            "user token straight to the proxy": token(typ="vnd.backstage.user"),
            "forged signature": token(key=OTHER), "unknown key": token(kid="k2"),
            "another plugin": token(sub="catalog"), "other audience": token(aud="catalog"),
            "expired": token(exp=-60), "no user behind it": token(obo=None),
            "service instead of user": token(obo="plugin:catalog"),
        }.items():
            with self.subTest(name):
                self.denied(header)


if __name__ == "__main__":
    unittest.main()
