"""Minimal FDT (flattened device tree) reader/writer for the S31 dtb surgery."""
import struct


class Node:
    def __init__(self, name, parent=None):
        self.name = name
        self.parent = parent
        self.props = []          # list of (name, bytes)
        self.children = []

    def get(self, name):
        for k, v in self.props:
            if k == name:
                return v
        return None

    def set(self, name, value):
        for i, (k, _) in enumerate(self.props):
            if k == name:
                self.props[i] = (name, value)
                return
        self.props.append((name, value))

    def remove_prop(self, name):
        self.props = [(k, v) for k, v in self.props if k != name]

    def child(self, name):
        for c in self.children:
            if c.name == name:
                return c
        return None

    def path(self):
        if self.parent is None:
            return '/'
        p = self.parent.path()
        return (p if p.endswith('/') else p + '/') + self.name

    def walk(self):
        yield self
        for c in self.children:
            yield from c.walk()


def _align4(b, pad=b'\x00'):
    return b + pad * ((4 - len(b) % 4) % 4)


def parse(blob):
    magic, total, off_struct, off_strings, off_rsv, _, _, _, size_str, size_struct = \
        struct.unpack('>10I', blob[0:40])
    assert magic == 0xd00dfeed, 'bad magic'
    strings = blob[off_strings:off_strings + size_str]
    root = Node('', None)
    stack = [root]
    pos = off_struct
    while True:
        tok = struct.unpack('>I', blob[pos:pos + 4])[0]
        pos += 4
        if tok == 1:
            end = blob.index(b'\x00', pos)
            name = blob[pos:end].decode('latin1')
            pos += (end - pos + 1 + 3) & ~3
            n = Node(name, stack[-1])
            stack[-1].children.append(n)
            stack.append(n)
        elif tok == 2:
            stack.pop()
        elif tok == 3:
            ln, nameoff = struct.unpack('>II', blob[pos:pos + 8])
            pos += 8
            val = blob[pos:pos + ln]
            pos += (ln + 3) & ~3
            end = strings.index(b'\x00', nameoff)
            stack[-1].props.append((strings[nameoff:end].decode('latin1'), val))
        elif tok == 4:
            pass
        elif tok == 9:
            break
        else:
            raise ValueError('bad token 0x%x' % tok)
    rsv = blob[off_rsv:]
    return root


def serialize(root):
    # parse() wraps the real root in a synthetic node; unwrap it here.
    if (root.name == '' and not root.props and len(root.children) == 1
            and root.children[0].name == ''):
        root = root.children[0]

    strings = bytearray()
    names = {}

    def nameoff(n):
        if n not in names:
            names[n] = len(strings)
            strings.extend(n.encode('latin1') + b'\x00')
        return names[n]

    body = bytearray()

    def emit(node, is_root):
        body.extend(struct.pack('>I', 1))
        body.extend(_align4(node.name.encode('latin1') + b'\x00'))
        for k, v in node.props:
            body.extend(struct.pack('>III', 3, len(v), nameoff(k)))
            body.extend(_align4(bytes(v)))
        for c in node.children:
            emit(c, False)
        body.extend(struct.pack('>I', 2))

    emit(root, True)
    body.extend(struct.pack('>I', 9))

    rsv = struct.pack('>QQ', 0, 0)
    off_rsv = 40
    off_struct = off_rsv + len(rsv)
    off_strings = off_struct + len(body)
    total = off_strings + len(strings)
    header = struct.pack('>10I', 0xd00dfeed, total, off_struct, off_strings,
                         off_rsv, 17, 16, 0, len(strings), len(body))
    return header + rsv + bytes(body) + bytes(strings)
