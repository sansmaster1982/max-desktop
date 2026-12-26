"""Offline fixtures for test/dark_message_test.dart. Requires Python cryptography."""
import base64
from pathlib import Path
import sys
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parent))
from reference_beta3 import dark_message as dm

PHRASE = ' ключ e\u0301 🔑 '
TEXT = '\ufeffПривет, Max! 🌐\n'
BODY = b'\x00\x01\xfe\xff'


def generate():
    # Distinct deterministic salt/nonce pairs for the synthetic fixtures only.
    with patch.object(dm, 'urandom', side_effect=(
        bytes(range(start, start + length))
        for start in (0, 20, 40, 60)
        for length in (16, 12)
    )):
        print(dm.encrypt_text(TEXT, PHRASE))
        packets = (
            dm.encrypt_document(r'C:\out\тест.bin', BODY, PHRASE),
            dm._seal(2, b'\x89PNG\r\n\x1a\nabc', PHRASE),
            dm._seal(2, b'\x00\x03pic\xff\xd8\xffabc', PHRASE),
        )
        for packet in packets:
            print(base64.b64encode(packet).decode('ascii'))


if __name__ == '__main__':
    if len(sys.argv) == 3:
        # Optional reverse check of fresh Dart outputs from the round-trip tests.
        text, packet = sys.argv[1], base64.b64decode(sys.argv[2], validate=True)
        dm.validate_envelope(packet, PHRASE)
        if (dm.decrypt_text(text, PHRASE) != TEXT or
                dm.decrypt_document(packet, PHRASE) != ('тест.bin', BODY)):
            raise ValueError('Unexpected Dart fixture')
    else:
        generate()
