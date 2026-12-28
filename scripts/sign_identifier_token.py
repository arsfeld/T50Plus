import sys, base64, io
sys.path.insert(0, sys.argv[1])  # site-packages dir with unisoc_unlock
from unisoc_unlock.bundled_adb import fastboot, usb_exceptions
from cryptography.hazmat.primitives import hashes, serialization
from cryptography.hazmat.primitives.asymmetric import padding

PEM = sys.argv[2]

class TokenCollector:
    def __init__(self):
        self.chunks = []
    def __call__(self, fb_msg):
        header = fb_msg.header
        msg = fb_msg.message.decode('utf-8', errors='replace').strip()
        print(f'[raw] header={header} msg={msg!r}')
        if header == b'SN':
            self.chunks.append(msg)
        elif header == b'INFO':
            import re
            m = re.fullmatch(r'[0-9a-fA-F]+', msg)
            if m:
                self.chunks.append(msg)

dev = fastboot.FastbootCommands()
dev.ConnectDevice()

tok = TokenCollector()
dev.Oem('get_identifier_token', info_cb=tok)
full_hex = ''.join(tok.chunks)
print('concatenated hex:', full_hex)
id_padded = full_hex.ljust(2*64, '0')
id_raw = base64.b16decode(id_padded, casefold=True)
print('id_raw:', id_raw)

key = serialization.load_pem_private_key(open(PEM,'rb').read(), password=None)
sig = key.sign(id_raw, padding.PKCS1v15(), hashes.SHA256())
print('sig len', len(sig))

dev.Download(io.BytesIO(sig), source_len=len(sig))
print('Downloaded signature, sending unlock_bootloader...')
try:
    dev._SimpleCommand(b'flashing unlock_bootloader', timeout_ms=60*1000)
    print('SUCCESS: bootloader unlock command accepted')
except Exception as e:
    print('FAILED:', e)
dev.Close()
