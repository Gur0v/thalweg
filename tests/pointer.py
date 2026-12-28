"""A virtual mouse and a dialog for tests, in the few Wayland messages they need."""
import os, socket, struct, threading

LEFT, RIGHT = 0x110, 0x111


class Client:
    def __init__(self, path, *interfaces):
        """Bind the interfaces to the ids from 4 on"""
        self.sock = socket.socket(socket.AF_UNIX)
        self.sock.connect(path)
        self.send(1, 1, struct.pack("=I", 2))  # wl_display.get_registry
        names = {interface: name for name, interface, _ in self.globals()}
        for new, interface in enumerate(interfaces, 4):
            text = interface.encode() + b"\0"
            text += b"\0" * (-len(text) % 4)
            self.send(2, 0, struct.pack("=II", names[interface], len(interface) + 1) + text + struct.pack("=II", 1, new))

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

    def sync(self, new):
        self.send(1, 0, struct.pack("=I", new))
        next(e for e in self.events() if e[0] == new)


class Dialog(Client):
    """A window that, like GTK's, only tells its fixed size along with its first frame"""
    def __init__(self, path, width, height, grey, own_frame):
        super().__init__(path, "wl_compositor", "xdg_wm_base", "wp_single_pixel_buffer_manager_v1", "wp_viewporter",
                         "org_kde_kwin_server_decoration_manager")
        self.send(4, 0, struct.pack("=I", 9))  # create_surface
        self.send(5, 2, struct.pack("=II", 10, 9))  # get_xdg_surface
        self.send(10, 1, struct.pack("=I", 11))  # get_toplevel
        self.send(6, 1, struct.pack("=IIIII", 12, *[grey * 0x01010101] * 3, 0xFFFFFFFF))  # create_u32_rgba_buffer
        self.send(7, 1, struct.pack("=II", 13, 9))  # get_viewport
        self.send(9, 6)  # commit
        self.send(8, 0, struct.pack("=II", 14, 9))  # create
        self.send(14, 1, struct.pack("=I", 1 if own_frame else 2))  # request_mode
        self.size = struct.pack("=II", width, height)
        self.stuck = False
        threading.Thread(target=self.draw, daemon=True).start()

    def draw(self):
        for target, opcode, data in self.events():
            if (target, opcode) == (10, 0) and not self.stuck:  # configure
                self.send(10, 4, data)  # ack_configure
                self.send(11, 7, self.size)  # set_max_size
                self.send(11, 8, self.size)  # set_min_size
                self.send(13, 2, self.size)  # set_destination
                self.send(9, 1, struct.pack("=III", 12, 0, 0))  # attach
                self.send(9, 6)


class Pointer(Client):
    def __init__(self, path, width, height):
        super().__init__(path, "zwlr_virtual_pointer_manager_v1")
        self.size = width, height
        self.send(4, 0, struct.pack("=II", 0, 5))  # create_virtual_pointer
        self.sync()

    def sync(self):
        super().sync(6)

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
