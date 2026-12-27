"""Run with python3 -B .github/scripts/test_check_poco_certificate.py and JDK 17."""

import base64
import os
from pathlib import Path
import re
import subprocess
import tempfile
import textwrap
import unittest


WORKFLOW = Path(__file__).resolve().parents[1] / "workflows/poco-certificate.yml"
PIN = "593c8bd421f41b446c96645e06c72de9537125b4ef6835e8e3b2ffb29274b242"
MARKER = "synthetic-input-marker"
FIXTURE = """
import java.io.ByteArrayOutputStream;
import java.nio.file.Path;
import java.security.KeyStore;
import java.security.MessageDigest;
import java.security.cert.Certificate;
import java.util.Base64;
import java.util.HexFormat;
import javax.crypto.EncryptedPrivateKeyInfo;

class Fixture {
    public static void main(String[] args) throws Exception {
        var file = Path.of(System.getProperty("java.home"), "lib/security/cacerts");
        var roots = KeyStore.getInstance(file.toFile(), (char[]) null);
        var cert = roots.getCertificate(roots.aliases().nextElement());
        var sha = MessageDigest.getInstance("SHA-256");
        var expected = sha.digest(cert.getEncoded());
        var store = KeyStore.getInstance(System.getenv("TEST_FORMAT"));
        store.load(null, null);
        String alias = "watchparty-test";

        if (CertificateCheck.matches(store, expected)) throw new AssertionError("empty store");
        // Both formats validate the envelope. The payload is one inert byte.
        var dummy = new EncryptedPrivateKeyInfo("1.2.3.4", new byte[] {0}).getEncoded();
        var chain = new Certificate[] {cert};
        store.setKeyEntry("other", dummy, chain);
        if (CertificateCheck.matches(store, expected)) throw new AssertionError("wrong alias");
        store.setCertificateEntry(alias, cert);
        if (CertificateCheck.matches(store, expected)) throw new AssertionError("trust only");
        store.deleteEntry(alias);
        store.setKeyEntry(alias, dummy, chain);
        if (!CertificateCheck.matches(store, expected)) throw new AssertionError("DER match");
        var spki = sha.digest(cert.getPublicKey().getEncoded());
        if (CertificateCheck.matches(store, spki)) throw new AssertionError("public key digest");
        System.out.println(HexFormat.of().formatHex(expected));
        expected[0] ^= 1;
        if (CertificateCheck.matches(store, expected)) throw new AssertionError("wrong digest");

        var output = new ByteArrayOutputStream();
        store.store(output, System.getenv("STORE_PASSWORD").toCharArray());
        System.out.print(Base64.getEncoder().encodeToString(output.toByteArray()));
    }
}
"""


class CertificateCheckTest(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        temp = tempfile.TemporaryDirectory()
        cls.addClassCleanup(temp.cleanup)
        cls.root = Path(temp.name)
        source = re.search(r"<<'JAVA'\n(.*?)^ *JAVA *$", WORKFLOW.read_text(), re.M | re.S)
        if source is None:
            raise AssertionError("Missing inline Java certificate checker")
        cls.source = textwrap.dedent(source[1])
        (cls.root / "CertificateCheck.java").write_text(cls.source)
        (cls.root / "Fixture.java").write_text(FIXTURE)
        subprocess.run(
            ["javac", "--release", "17", "CertificateCheck.java", "Fixture.java"],
            cwd=cls.root, check=True, timeout=30, env={"PATH": os.environ["PATH"]},
        )

    def java(self, name, **env):
        return subprocess.run(
            ["java", name], cwd=self.root, capture_output=True, text=True,
            timeout=15, env={"PATH": os.environ["PATH"], **env},
        )

    def assert_failure(self, status, **env):
        result = self.java("CertificateCheck", **env)
        self.assertNotEqual(result.returncode, 0)
        self.assertEqual(result.stdout, status + "\n")
        self.assertEqual(result.stderr, "")

    def test_only_intended_key_entry_and_certificate_der_match(self):
        for kind in ("JKS", "PKCS12"):
            with self.subTest(kind=kind):
                self.check_store(kind)

    def check_store(self, kind):
        fixture = self.java("Fixture", TEST_FORMAT=kind, STORE_PASSWORD=MARKER)
        self.assertEqual(fixture.returncode, 0, fixture.stderr)
        digest, store = fixture.stdout.splitlines()
        self.assert_failure("MISMATCH", STORE_B64=store, STORE_PASSWORD=MARKER)
        self.assert_failure("UNAVAILABLE", STORE_B64=store, STORE_PASSWORD="")
        self.assert_failure("UNAVAILABLE", STORE_B64=store, STORE_PASSWORD="wrong")

        # Substitute only the pin in a temporary copy to exercise the success path.
        self.assertIn(f'EXPECTED = "{PIN}"', self.source)
        copy = self.root / "Synthetic.java"
        copy.write_text(self.source.replace(PIN, digest))
        wrapped = textwrap.fill(store, width=76)
        result = self.java(str(copy), STORE_B64=wrapped, STORE_PASSWORD=MARKER)
        self.assertEqual((result.returncode, result.stdout, result.stderr), (0, "MATCH\n", ""))

    def test_unreadable_inputs_reveal_only_status(self):
        self.assert_failure("UNAVAILABLE")
        malformed = base64.b64encode(MARKER.encode()).decode()
        malformed_p12 = base64.b64encode(b"\x30" + MARKER.encode()).decode()
        for value in ("", "!" + MARKER, malformed, malformed_p12):
            with self.subTest(value=value):
                self.assert_failure("UNAVAILABLE", STORE_B64=value, STORE_PASSWORD=MARKER)


if __name__ == "__main__":
    unittest.main()
