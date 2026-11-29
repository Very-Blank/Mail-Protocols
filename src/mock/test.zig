const std = @import("std");

const Mock = @import("mock.zig");

const Test = @This();

pub const Address = struct {
    address: u32,
    port: u16,
};

connecting: std.AutoHashMapUnmanaged(Address, *Socket) = .empty,
listening: std.AutoHashMapUnmanaged(Address, *ServerSocket) = .empty,
allocator: std.mem.Allocator,

pub fn init(
    allocator: std.mem.Allocator,
) Test {
    return .{
        .allocator = allocator,
    };
}

pub fn deinit(self: *Test) void {
    self.connecting.deinit(self.allocator);
    self.listening.deinit(self.allocator);
}

pub fn addSocket(self: *Test, address: Address, socket: *Socket) void {
    self.connecting.put(self.allocator, address, socket) catch @panic("OOM");
}

pub fn addServerSocket(self: *Test, address: Address, socket: *ServerSocket) void {
    self.listening.put(self.allocator, address, socket) catch @panic("OOM");
}

/// Moving Test after getting the interface is undefined behaviour.
/// Adding sockets after getting interface is also undefined behaviour.
pub fn interface(self: *Test) Mock {
    return .{ .ptr = self, .vtable = &vtable };
}

const vtable: Mock.VTable = .{
    .listen = Test.listen,
    .connect = Test.connect,
};

pub const ServerScript = union(enum) {
    accept: union(enum) {
        ok: *Socket,
        err: Mock.Error,
    },
};

pub const ServerSocket = struct {
    script: std.ArrayList(ServerScript) = .empty,
    state: usize = 0,
    closed: bool = false,

    pub const empty: ServerSocket = .{
        .script = .empty,
        .state = 0,
        .closed = false,
    };

    const vtable: Mock.ServerSocket.VTable = .{
        .accept = ServerSocket.accept,
        .close = ServerSocket.close,
    };

    pub fn deinit(self: *ServerSocket, allocator: std.mem.Allocator) void {
        self.script.deinit(allocator);
    }

    pub fn accept(server_socket: *Mock.ServerSocket, mock: Mock) Mock.Error!Mock.Socket {
        _ = mock;
        // const test_mock: *Test = @ptrCast(@alignCast(mock.ptr));
        const test_socket: *ServerSocket = @ptrCast(@alignCast(server_socket.ptr));

        std.debug.assert(!test_socket.closed);

        defer test_socket.state += 1;

        switch (test_socket.script.items[test_socket.state]) {
            .accept => |capture| switch (capture) {
                .ok => |socket| {
                    return .{
                        .ptr = @ptrCast(socket),
                        .vtable = &Socket.vtable,
                    };
                },
                .err => |err| return err,
            },
        }
    }

    pub fn close(server_socket: *Mock.ServerSocket, mock: Mock) void {
        _ = mock;
        // const test_mock: *Test = @ptrCast(@alignCast(mock.ptr));
        const test_socket: *ServerSocket = @ptrCast(@alignCast(server_socket.ptr));

        std.debug.assert(!test_socket.closed and test_socket.script.items.len == test_socket.state);

        test_socket.closed = true;
    }
};

pub const SocketScript = union(enum) {
    on_write: union(enum) {
        ok: struct { info: []const u8, length: usize },
        err: Mock.Error,
    },
    on_read: union(enum) {
        ok: []const u8,
        err: Mock.Error,
    },
};

pub const Socket = struct {
    script: std.ArrayList(SocketScript),
    state: usize,
    writes: std.ArrayList(u8),
    closed: bool,
    divergence: ?usize,

    pub const empty: Socket = .{
        .script = .empty,
        .state = 0,
        .writes = .empty,
        .closed = false,
        .divergence = null,
    };

    const vtable: Mock.Socket.VTable = .{
        .read = Socket.read,
        .write = Socket.write,
        .close = Socket.close,
    };

    pub fn deinit(self: *Socket, allocator: std.mem.Allocator) void {
        self.script.deinit(allocator);
        self.writes.deinit(allocator);
    }

    pub fn printDebugInfo(self: *Socket) void {
        std.debug.print("Divergence:\n", .{});

        for (self.script.items, 0..) |script, i| {
            switch (script) {
                .on_write => |capture| switch (capture) {
                    .ok => |data| {
                        std.debug.print("|{d: <3} on write: {s}\n", .{ i, data.info });
                    },
                    .err => |err| {
                        std.debug.print("|{d: <3} on write error: {any}\n", .{ i, err });
                    },
                },
                .on_read => |capture| switch (capture) {
                    .ok => |data| {
                        std.debug.print("|{d: <3} on read: {q}\n", .{ i, data });
                    },
                    .err => |err| {
                        std.debug.print("|{d: <3} on read error: {any}\n", .{ i, err });
                    },
                },
            }

            if ((self.divergence orelse i +% 1) == i) {
                std.debug.print("     ^\n...\n\n", .{});
                break;
            }
        }

        std.debug.print("Socket read:\n{s}\n", .{self.writes.items});
    }

    pub fn verify(self: *Socket) !void {
        if (self.divergence == null)
            return;

        self.printDebugInfo();
        return error.TestUnexpectedResult;
    }

    fn diverge(self: *Socket) Mock.Error {
        if (self.divergence == null)
            self.divergence = self.state;

        return error.Unexpected;
    }

    pub fn read(socket: *Mock.Socket, mock: Mock, buf: []u8) Mock.Error!usize {
        _ = mock;
        const test_socket: *Socket = @ptrCast(@alignCast(socket.ptr));
        std.debug.assert(!test_socket.closed);

        if (test_socket.script.items.len == test_socket.state)
            return test_socket.diverge();

        defer test_socket.state += 1;

        switch (test_socket.script.items[test_socket.state]) {
            .on_read => |capture| switch (capture) {
                .ok => |data| {
                    const length = @min(buf.len, data.len);
                    @memcpy(buf[0..length], data[0..length]);

                    return length;
                },
                .err => |err| return err,
            },
            .on_write => {
                return test_socket.diverge();
            },
        }
    }

    pub fn write(socket: *Mock.Socket, mock: Mock, buf: []const u8) Mock.Error!usize {
        const test_mock: *Test = @ptrCast(@alignCast(mock.ptr));
        const test_socket: *Socket = @ptrCast(@alignCast(socket.ptr));
        std.debug.assert(!test_socket.closed);

        if (test_socket.script.items.len == test_socket.state)
            return test_socket.diverge();

        switch (test_socket.script.items[test_socket.state]) {
            .on_read => {
                return test_socket.diverge();
            },
            .on_write => |capture| {
                defer test_socket.state += 1;

                switch (capture) {
                    .ok => |data| {
                        const len = @min(buf.len, data.length);
                        test_socket.writes.appendSlice(test_mock.allocator, buf[0..len]) catch @panic("OOM");

                        return len;
                    },
                    .err => |err| {
                        return err;
                    },
                }
            },
        }
    }

    pub fn close(socket: *Mock.Socket, mock: Mock) void {
        _ = mock;
        const test_socket: *Socket = @ptrCast(@alignCast(socket.ptr));

        if (test_socket.closed or test_socket.script.items.len != test_socket.state)
            test_socket.diverge() catch return;

        test_socket.closed = true;
    }
};

pub fn listen(mock_ptr: *anyopaque, port: u16, address: u32, backlog: u32) Mock.Error!Mock.ServerSocket {
    const test_mock: *Test = @ptrCast(@alignCast(mock_ptr));

    _ = backlog;

    return .{
        .ptr = @ptrCast(test_mock.listening.get(.{ .address = address, .port = port }) orelse @panic("Socket didn't exist")),
        .vtable = &ServerSocket.vtable,
    };
}

pub fn connect(mock_ptr: *anyopaque, port: u16, address: u32) Mock.Error!Mock.Socket {
    const test_mock: *Test = @ptrCast(@alignCast(mock_ptr));

    return .{
        .ptr = @ptrCast(test_mock.connecting.get(.{ .address = address, .port = port }) orelse @panic("Socket didn't exist")),
        .vtable = &Socket.vtable,
    };
}
