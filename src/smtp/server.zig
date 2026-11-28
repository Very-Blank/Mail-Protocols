const std = @import("std");
const Mock = @import("mock").Mock;
const Test = @import("mock").Test;

const ClientHandler = @import("client_handler.zig");
const ReplyCodes = @import("reply_codes.zig").ReplyCodes;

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

fn runSessionTest(
    socket_script: []const Test.SocketScript,
    comptime expected_reply_codes: []const ReplyCodes,
) !void {
    const allocator: std.mem.Allocator = std.testing.allocator;

    var test_mock: Test = .init(allocator);
    defer test_mock.deinit();

    var client_socket: Test.Socket = .empty;
    defer client_socket.deinit(allocator);

    for (socket_script) |action|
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

        smtp_server.run(mock) catch |err| {
            try client_socket.verify();

            return err;
        };
    }

    try client_socket.verify();

    var lines = std.mem.splitSequence(u8, client_socket.writes.items, "\r\n");
    inline for (expected_reply_codes) |reply_code|
        try std.testing.expectStringStartsWith(
            lines.next() orelse return error.TestUnexpectedResult,
            comptime std.fmt.comptimePrint("{d} ", .{@backingInt(reply_code)}),
        );
    try std.testing.expectEqualStrings("", lines.rest());

    try std.testing.expect(client_socket.closed);
    try std.testing.expect(server_socket.closed);
}

test "Connect to smtp server and quit" {
    try runSessionTest(
        &.{
            .{ .on_write = .{ .ok = .{ .info = "service is ready", .length = 512 } } },
            .{ .on_read = .{ .ok = "QUIT\r\n" } },
            .{ .on_write = .{ .ok = .{ .info = "service is closing", .length = 512 } } },
        },
        &.{ .service_ready, .service_closing },
    );
}

test "SMTP server completes a basic mail transaction" {
    try runSessionTest(
        &.{
            .{ .on_write = .{ .ok = .{ .info = "service is ready", .length = 512 } } },
            .{ .on_read = .{ .ok = "HELO example.com\r\n" } },
            .{ .on_write = .{ .ok = .{ .info = "greeting was accepted", .length = 512 } } },
            .{ .on_read = .{ .ok = "MAIL FROM:<sender@example.com>\r\n" } },
            .{ .on_write = .{ .ok = .{ .info = "sender was accepted", .length = 512 } } },
            .{ .on_read = .{ .ok = "RCPT TO:<recipient@example.com>\r\n" } },
            .{ .on_write = .{ .ok = .{ .info = "recipient was accepted", .length = 512 } } },
            .{ .on_read = .{ .ok = "DATA\r\n" } },
            .{ .on_write = .{ .ok = .{ .info = "ready for message data", .length = 512 } } },
            .{ .on_read = .{ .ok = "Subject: Greetings\r\n\r\nHello, world!\r\n.\r\n" } },
            .{ .on_write = .{ .ok = .{ .info = "message was accepted", .length = 512 } } },
            .{ .on_read = .{ .ok = "QUIT\r\n" } },
            .{ .on_write = .{ .ok = .{ .info = "service is closing", .length = 512 } } },
        },
        &.{
            .service_ready,
            .action_ok,
            .action_ok,
            .action_ok,
            .start_mail_input,
            .action_ok,
            .service_closing,
        },
    );
}

test "SMTP server accepts multiple recipients in one mail transaction" {
    try runSessionTest(
        &.{
            .{ .on_write = .{ .ok = .{ .info = "service is ready", .length = 512 } } },
            .{ .on_read = .{ .ok = "HELO example.com\r\n" } },
            .{ .on_write = .{ .ok = .{ .info = "greeting was accepted", .length = 512 } } },
            .{ .on_read = .{ .ok = "MAIL FROM:<sender@example.com>\r\n" } },
            .{ .on_write = .{ .ok = .{ .info = "sender was accepted", .length = 512 } } },
            .{ .on_read = .{ .ok = "RCPT TO:<first@example.com>\r\n" } },
            .{ .on_write = .{ .ok = .{ .info = "first recipient was accepted", .length = 512 } } },
            .{ .on_read = .{ .ok = "RCPT TO:<second@example.com>\r\n" } },
            .{ .on_write = .{ .ok = .{ .info = "second recipient was accepted", .length = 512 } } },
            .{ .on_read = .{ .ok = "DATA\r\n" } },
            .{ .on_write = .{ .ok = .{ .info = "ready for message data", .length = 512 } } },
            .{ .on_read = .{ .ok = "Subject: Group message\r\n\r\nHello, recipients!\r\n.\r\n" } },
            .{ .on_write = .{ .ok = .{ .info = "message was accepted", .length = 512 } } },
            .{ .on_read = .{ .ok = "QUIT\r\n" } },
            .{ .on_write = .{ .ok = .{ .info = "service is closing", .length = 512 } } },
        },
        &.{
            .service_ready,
            .action_ok,
            .action_ok,
            .action_ok,
            .action_ok,
            .start_mail_input,
            .action_ok,
            .service_closing,
        },
    );
}

test "SMTP server accepts dot-transparent message data" {
    try runSessionTest(
        &.{
            .{ .on_write = .{ .ok = .{ .info = "service is ready", .length = 512 } } },
            .{ .on_read = .{ .ok = "HELO example.com\r\n" } },
            .{ .on_write = .{ .ok = .{ .info = "greeting was accepted", .length = 512 } } },
            .{ .on_read = .{ .ok = "MAIL FROM:<sender@example.com>\r\n" } },
            .{ .on_write = .{ .ok = .{ .info = "sender was accepted", .length = 512 } } },
            .{ .on_read = .{ .ok = "RCPT TO:<recipient@example.com>\r\n" } },
            .{ .on_write = .{ .ok = .{ .info = "recipient was accepted", .length = 512 } } },
            .{ .on_read = .{ .ok = "DATA\r\n" } },
            .{ .on_write = .{ .ok = .{ .info = "ready for message data", .length = 512 } } },
            .{ .on_read = .{ .ok = "Subject: Leading dot\r\n\r\n..literal-leading-dot\r\n.\r\n" } },
            .{ .on_write = .{ .ok = .{ .info = "dot-transparent message was accepted", .length = 512 } } },
            .{ .on_read = .{ .ok = "QUIT\r\n" } },
            .{ .on_write = .{ .ok = .{ .info = "service is closing", .length = 512 } } },
        },
        &.{
            .service_ready,
            .action_ok,
            .action_ok,
            .action_ok,
            .start_mail_input,
            .action_ok,
            .service_closing,
        },
    );
}
