const std = @import("std");
const Mock = @import("mock").Mock;

const ClientHandler = @import("client_handler.zig");

port: u16,
address: u32,
socket: Mock.ServerSocket,
max_iterations: union(enum) { none: void, count: usize } = .{ .none = {} },

const Self = @This();

pub fn init(
    mock: Mock,
    address: struct {
        port: u16 = 6000,
        address: u32 = @bitCast([4]u8{ 127, 0, 0, 1 }),
    },
) !Self {
    return .{
        .port = address.port,
        .address = address.address,
        .socket = try mock.listen(address.port, address.address, 1),
    };
}

pub fn deinit(self: *Self, mock: Mock) void {
    self.socket.close(mock);
}

pub fn run(self: *Self, mock: Mock) !void {
    var iterations: usize = 0;
    while (switch (self.max_iterations) {
        .count => |count| if (iterations < count) true else false,
        .none => true,
    }) : (iterations +%= 1) {
        var client: ClientHandler = .{
            .socket = try self.socket.accept(mock),
        };

        try client.serve(mock);
        defer client.deinit(mock);
    }
}

test "Connect to smtp server and quit" {
    const Test = @import("mock").Test;
    const allocator: std.mem.Allocator = std.testing.allocator;

    var test_mock: Test = .init(allocator);
    defer test_mock.deinit();

    var client_socket: Test.Socket = .empty;
    defer client_socket.deinit(allocator);

    for (@as([]const Test.SocketScript, &.{
        .{ .on_write = .{ .ok = 512 } },
        .{ .on_read = .{ .ok = "QUIT\r\n" } },
        .{ .on_write = .{ .ok = 512 } },
    })) |action|
        try client_socket.script.append(allocator, action);

    var server_socket: Test.ServerSocket = .empty;
    defer server_socket.deinit(allocator);

    try server_socket.script.append(allocator, .{ .accept = .{ .ok = &client_socket } });

    test_mock.addServerSocket(
        .{
            .address = @bitCast([4]u8{ 127, 0, 0, 1 }),
            .port = 6000,
        },
        &server_socket,
    );

    const mock = test_mock.interface();

    {
        var smtp_server: Self = try .init(mock, .{});
        defer smtp_server.deinit(mock);
        smtp_server.max_iterations = .{ .count = 1 };

        try smtp_server.run(mock);
    }

    var lines = std.mem.splitSequence(u8, client_socket.writes.items, "\r\n");
    try std.testing.expectStringStartsWith(lines.next() orelse return error.TestUnexpectedResult, "220 ");
    try std.testing.expectStringStartsWith(lines.next() orelse return error.TestUnexpectedResult, "221 ");
    try std.testing.expectEqualStrings("", lines.rest());

    try std.testing.expect(client_socket.closed);
    try std.testing.expect(server_socket.closed);
}
