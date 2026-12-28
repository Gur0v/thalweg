"""A virtual mouse and windows for tests, in the few Wayland messages they need."""
import os, socket, struct, threading

LEFT, RIGHT = 0x110, 0x111


class Client:
    def __init__(self, path, *interfaces):
        """Bind the interfaces to the ids from 4 on"""
        self.sock = socket.socket(socket.AF_UNIX)
        self.sock.connect(path)
        self.send(1, 1, struct.pack("=I", 2))  # wl_display.get_registry
        names = self.globals()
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
        found = {}
        for target, _, data in self.events():
            if target == 3:
                return found
            if target == 2:
                name, size = struct.unpack("=II", data[:8])
                found[data[8:7 + size].decode()] = name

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


class App(Client):
    """A window that takes any size it gets, counts the keys it gets, and with drag starts a drag and drop on a click.
    With once it draws a single frame, when it has heard of that many sizes, and only for the first of them."""
    def __init__(self, path, grey, draws=True, drag=False, once=0):
        super().__init__(path, "wl_compositor", "xdg_wm_base", "wp_single_pixel_buffer_manager_v1", "wp_viewporter",
                         "wl_seat", "wl_data_device_manager")
        self.draws, self.drag, self.keys, self.size = draws, drag, 0, (400, 200)
        self.once, self.heard, self.states = once, [], []
        self.send(4, 0, struct.pack("=I", 10))  # create_surface
        self.send(5, 2, struct.pack("=II", 11, 10))  # get_xdg_surface
        self.send(11, 1, struct.pack("=I", 12))  # get_toplevel
        self.send(6, 1, struct.pack("=IIIII", 13, *[grey * 0x01010101] * 3, 0xFFFFFFFF))  # create_u32_rgba_buffer
        self.send(7, 1, struct.pack("=II", 14, 10))  # get_viewport
        self.send(8, 0, struct.pack("=I", 15))  # get_pointer
        self.send(8, 1, struct.pack("=I", 16))  # get_keyboard
        self.send(9, 1, struct.pack("=II", 17, 8))  # get_data_device
        self.send(12, 3, struct.pack("=I4s", 4, b"app"))  # set_app_id
        if not draws:  # as a dialog, which thalweg gives a place before its first frame
            self.send(12, 7, struct.pack("=II", *self.size))  # set_max_size
            self.send(12, 8, struct.pack("=II", *self.size))  # set_min_size
        self.send(10, 6)  # commit
        threading.Thread(target=self.loop, daemon=True).start()

    def full(self, on):
        self.send(12, 11, struct.pack("=I", 0)) if on else self.send(12, 12)

    def close(self):
        self.sock.shutdown(socket.SHUT_RDWR)

    def frame(self, serial):
        self.send(11, 4, serial)  # ack_configure
        self.send(14, 2, struct.pack("=II", *self.size))  # set_destination
        self.send(10, 1, struct.pack("=III", 13, 0, 0))  # attach
        self.send(10, 6)

    def loop(self):
        try:
            for target, opcode, data in self.events():
                if (target, opcode) == (12, 0):  # configure
                    self.size = max(struct.unpack("=II", data[:8]), (1, 1))
                    self.states.append(set(struct.unpack(f"={len(data) // 4 - 3}I", data[12:])))
                elif (target, opcode) == (11, 0) and self.once:
                    self.heard.append(data)
                    if len(self.heard) == self.once:
                        self.frame(self.heard[0])
                    elif len(self.heard) > self.once:
                        self.send(11, 4, data)  # ack_configure
                elif (target, opcode) == (11, 0) and self.draws:  # configure
                    self.frame(data)
                elif (target, opcode) == (15, 3) and self.drag:  # button
                    serial, _, _, down = struct.unpack("=IIII", data)
                    if down:
                        self.send(17, 0, struct.pack("=IIII", 0, 10, 0, serial))  # start_drag
                elif (target, opcode) == (16, 3):  # key
                    self.keys += 1
        except (RuntimeError, OSError):
            pass  # closed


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

    def drag(self, start, stop, button=LEFT):
        self.move(*start)
        self.button(button, 1)
        self.move(*stop)
        self.button(button, 0)
