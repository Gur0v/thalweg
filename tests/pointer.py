"""A virtual mouse for tests: just enough Wayland to move and press."""
import os, socket, struct

LEFT, RIGHT = 0x110, 0x111


class Pointer:
    def __init__(self, path, width, height):
        self.size = width, height
        self.sock = socket.socket(socket.AF_UNIX)
        self.sock.connect(path)
        self.send(1, 1, struct.pack("=I", 2))  # wl_display.get_registry
        for name, interface, version in self.globals():
            if interface == "zwlr_virtual_pointer_manager_v1":
                text = interface.encode() + b"\0"
                text += b"\0" * (-len(text) % 4)
                self.send(2, 0, struct.pack("=II", name, len(interface) + 1) + text + struct.pack("=II", 1, 4))
                self.send(4, 0, struct.pack("=II", 0, 5))  # create_virtual_pointer
                self.sync(6)
                return
        raise RuntimeError("no virtual pointer support")

    def send(self, target, opcode, data=b""):
        self.sock.sendall(struct.pack("=II", target, (len(data) + 8) << 16 | opcode) + data)

    def events(self):
        while True:
            target, word = struct.unpack("=II", self.read(8))
            data = self.read((word >> 16) - 8)
            if target == 1 and word & 0xFFFF == 0:
                raise RuntimeError(f"protocol error: {data}")
            yield target, word & 0xFFFF, data

    def read(self, size):
        data = b""
        while len(data) < size:
            more = self.sock.recv(size - len(data))
            if not more:
                raise RuntimeError("the compositor hung up")
            data += more
        return data

    def globals(self):
        self.send(1, 0, struct.pack("=I", 3))
        found = []
        for target, _, data in self.events():
            if target == 3:
                return found
            if target == 2:
                name, size = struct.unpack("=II", data[:8])
                found.append((name, data[8:7 + size].decode(), struct.unpack("=I", data[-4:])[0]))

    def sync(self, new=6):
        self.send(1, 0, struct.pack("=I", new))
        next(e for e in self.events() if e[0] == new)

    def move(self, x, y):
        self.send(5, 1, struct.pack("=IIIII", 0, x, y, *self.size))
        self.send(5, 4)
        self.sync()

    def button(self, button, down):
        self.send(5, 2, struct.pack("=III", 0, button, down))
        self.send(5, 4)
        self.sync()

    def drag(self, start, *stops, button=LEFT):
        self.move(*start)
        self.button(button, 1)
        for stop in stops:
            self.move(*stop)
        self.button(button, 0)
