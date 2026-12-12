"""Patch the WROOM-3 rc3 image's existing DTB and recompute the kernel CRC."""
import argparse
import struct
import zlib
from pathlib import Path

import edt

parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument('image', type=Path)
parser.add_argument('output', type=Path)
args = parser.parse_args()
DTB_OFF = 0x53dc00
DTB_SIZE = 0x1a65
MAN = 0x60FFF4

img = bytearray(args.image.read_bytes())
root = edt.parse(bytes(img[DTB_OFF:DTB_OFF + DTB_SIZE]))

emac = [n for n in root.walk() if n.name.startswith('ethernet@')][0]
emac.set('status', b'okay\x00')
emac.set('phy-mode', b'rgmii-id\x00')
emac.set('fixed-link', struct.pack('>5I', 0, 100, 1, 0, 0))
for n in root.walk():
    if n.name.startswith('pinctrl@'):
        n.remove_prop('gpio-line-names')

new = edt.serialize(root)
print('new dtb 0x%x (old 0x%x)' % (len(new), DTB_SIZE))
assert len(new) <= DTB_SIZE

# 校验：重新解析，确认根节点属性还在
check = edt.parse(new)
real = check.children[0] if (check.name == '' and check.children) else check
print('root props:', [k for k, _ in real.props][:6])
emac2 = [n for n in check.walk() if n.name.startswith('ethernet@')][0]
print('emac status=%s phy-mode=%s fixed-link=%s' % (
    emac2.get('status'), emac2.get('phy-mode'), emac2.get('fixed-link').hex()))

img[DTB_OFF:DTB_OFF + len(new)] = new
img[DTB_OFF + len(new):DTB_OFF + DTB_SIZE] = b'\x00' * (DTB_SIZE - len(new))

magic, size, crc = struct.unpack('<III', img[MAN:MAN + 12])
assert magic == 0x455A4953
data = bytes(img[0x210000:0x210000 + size])
newcrc = zlib.crc32(data) & 0xffffffff
img[MAN + 8:MAN + 12] = struct.pack('<I', newcrc)
print('manifest size=0x%x crc=%08x -> %08x' % (size, crc, newcrc))

with args.output.open('xb') as output:
    output.write(img)
print('written', args.output)
