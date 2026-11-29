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
    expected_reply_codes: []const ReplyCodes,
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
    for (expected_reply_codes) |reply_code| {
        var expected_code: [4]u8 = undefined;
        const expected_prefix = try std.fmt.bufPrint(
            &expected_code,
            "{d} ",
            .{@backingInt(reply_code)},
        );

        try std.testing.expectStringStartsWith(
            lines.next() orelse return error.TestUnexpectedResult,
            expected_prefix,
        );
    }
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

test "SMTP server rejects the recipient above its buffer limit" {
    const allocator = std.testing.allocator;
    const recipient = "RCPT TO:<recipient@example.com>\r\n";

    var socket_script: std.ArrayList(Test.SocketScript) = .empty;
    defer socket_script.deinit(allocator);

    var expected_reply_codes: std.ArrayList(ReplyCodes) = .empty;
    defer expected_reply_codes.deinit(allocator);

    try socket_script.append(allocator, .{
        .on_write = .{ .ok = .{ .info = "service is ready", .length = 512 } },
    });
    try expected_reply_codes.append(allocator, .service_ready);

    try socket_script.append(allocator, .{ .on_read = .{ .ok = "HELO example.com\r\n" } });
    try socket_script.append(allocator, .{
        .on_write = .{ .ok = .{ .info = "HELO was accepted", .length = 512 } },
    });
    try expected_reply_codes.append(allocator, .action_ok);

    try socket_script.append(allocator, .{ .on_read = .{ .ok = "MAIL FROM:<sender@example.com>\r\n" } });
    try socket_script.append(allocator, .{
        .on_write = .{ .ok = .{ .info = "sender was accepted", .length = 512 } },
    });
    try expected_reply_codes.append(allocator, .action_ok);

    for (0..100) |_| {
        try socket_script.append(allocator, .{ .on_read = .{ .ok = recipient } });
        try socket_script.append(allocator, .{
            .on_write = .{ .ok = .{ .info = "recipient was accepted", .length = 512 } },
        });
        try expected_reply_codes.append(allocator, .action_ok);
    }

    try socket_script.append(allocator, .{ .on_read = .{ .ok = recipient } });
    try socket_script.append(allocator, .{
        .on_write = .{ .ok = .{ .info = "recipient limit was reached", .length = 512 } },
    });
    try expected_reply_codes.append(allocator, .insufficient_system_storage);

    try socket_script.append(allocator, .{ .on_read = .{ .ok = "DATA\r\n" } });
    try socket_script.append(allocator, .{
        .on_write = .{ .ok = .{ .info = "ready for message data", .length = 512 } },
    });
    try expected_reply_codes.append(allocator, .start_mail_input);

    try socket_script.append(allocator, .{ .on_read = .{ .ok = "message for accepted recipients\r\n.\r\n" } });
    try socket_script.append(allocator, .{
        .on_write = .{ .ok = .{ .info = "message was accepted", .length = 512 } },
    });
    try expected_reply_codes.append(allocator, .action_ok);

    try socket_script.append(allocator, .{ .on_read = .{ .ok = "QUIT\r\n" } });
    try socket_script.append(allocator, .{
        .on_write = .{ .ok = .{ .info = "service is closing", .length = 512 } },
    });
    try expected_reply_codes.append(allocator, .service_closing);

    try runSessionTest(socket_script.items, expected_reply_codes.items);
}

test "SMTP server accepts a null reverse path" {
    try runSessionTest(
        &.{
            .{ .on_write = .{ .ok = .{ .info = "service is ready", .length = 512 } } },
            .{ .on_read = .{ .ok = "HELO example.com\r\n" } },
            .{ .on_write = .{ .ok = .{ .info = "HELO was accepted", .length = 512 } } },
            .{ .on_read = .{ .ok = "MAIL FROM:<>\r\n" } },
            .{ .on_write = .{ .ok = .{ .info = "null reverse path was accepted", .length = 512 } } },
            .{ .on_read = .{ .ok = "RCPT TO:<recipient@example.com>\r\n" } },
            .{ .on_write = .{ .ok = .{ .info = "recipient was accepted", .length = 512 } } },
            .{ .on_read = .{ .ok = "DATA\r\n" } },
            .{ .on_write = .{ .ok = .{ .info = "ready for message data", .length = 512 } } },
            .{ .on_read = .{ .ok = "delivery notification\r\n.\r\n" } },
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

test "SMTP server accepts RSET before MAIL" {
    try runSessionTest(
        &.{
            .{ .on_write = .{ .ok = .{ .info = "service is ready", .length = 512 } } },
            .{ .on_read = .{ .ok = "HELO example.com\r\n" } },
            .{ .on_write = .{ .ok = .{ .info = "HELO was accepted", .length = 512 } } },
            .{ .on_read = .{ .ok = "RSET\r\n" } },
            .{ .on_write = .{ .ok = .{ .info = "RSET was accepted", .length = 512 } } },
            .{ .on_read = .{ .ok = "MAIL FROM:<sender@example.com>\r\n" } },
            .{ .on_write = .{ .ok = .{ .info = "sender was accepted", .length = 512 } } },
            .{ .on_read = .{ .ok = "RCPT TO:<recipient@example.com>\r\n" } },
            .{ .on_write = .{ .ok = .{ .info = "recipient was accepted", .length = 512 } } },
            .{ .on_read = .{ .ok = "DATA\r\n" } },
            .{ .on_write = .{ .ok = .{ .info = "ready for message data", .length = 512 } } },
            .{ .on_read = .{ .ok = "message after RSET\r\n.\r\n" } },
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

test "SMTP server rejects a command line longer than 512 characters" {
    const allocator = std.testing.allocator;

    var command_line: std.ArrayList(u8) = .empty;
    defer command_line.deinit(allocator);

    try command_line.appendSlice(allocator, "HELO ");
    for (0..506) |_| {
        try command_line.append(allocator, 'a');
    }
    try command_line.appendSlice(allocator, "\r\n");
    try std.testing.expectEqual(@as(usize, 513), command_line.items.len);

    try runSessionTest(
        &.{
            .{ .on_write = .{ .ok = .{ .info = "service is ready", .length = 512 } } },
            .{ .on_read = .{ .ok = command_line.items } },
            .{ .on_write = .{ .ok = .{ .info = "line was rejected", .length = 512 } } },
            .{ .on_read = .{ .ok = "QUIT\r\n" } },
            .{ .on_write = .{ .ok = .{ .info = "service is closing", .length = 512 } } },
        },
        &.{
            .service_ready,
            .syntax_error_command_unrecognized,
            .service_closing,
        },
    );
}

test "SMTP server rejects a HELO domain containing a space" {
    try runSessionTest(
        &.{
            .{ .on_write = .{ .ok = .{ .info = "service is ready", .length = 512 } } },
            .{ .on_read = .{ .ok = "HELO example .com\r\n" } },
            .{ .on_write = .{ .ok = .{ .info = "invalid HELO was rejected", .length = 512 } } },
            .{ .on_read = .{ .ok = "HELO example.com\r\n" } },
            .{ .on_write = .{ .ok = .{ .info = "valid HELO was accepted", .length = 512 } } },
            .{ .on_read = .{ .ok = "QUIT\r\n" } },
            .{ .on_write = .{ .ok = .{ .info = "service is closing", .length = 512 } } },
        },
        &.{
            .service_ready,
            .syntax_error_in_parameters,
            .action_ok,
            .service_closing,
        },
    );
}

test "SMTP server rejects a MAIL path with an invalid domain" {
    try runSessionTest(
        &.{
            .{ .on_write = .{ .ok = .{ .info = "service is ready", .length = 512 } } },
            .{ .on_read = .{ .ok = "HELO example.com\r\n" } },
            .{ .on_write = .{ .ok = .{ .info = "HELO was accepted", .length = 512 } } },
            .{ .on_read = .{ .ok = "MAIL FROM:<sender@example .com>\r\n" } },
            .{ .on_write = .{ .ok = .{ .info = "invalid MAIL was rejected", .length = 512 } } },
            .{ .on_read = .{ .ok = "MAIL FROM:<sender@example.com>\r\n" } },
            .{ .on_write = .{ .ok = .{ .info = "valid MAIL was accepted", .length = 512 } } },
            .{ .on_read = .{ .ok = "QUIT\r\n" } },
            .{ .on_write = .{ .ok = .{ .info = "service is closing", .length = 512 } } },
        },
        &.{
            .service_ready,
            .action_ok,
            .syntax_error_in_parameters,
            .action_ok,
            .service_closing,
        },
    );
}

test "SMTP server rejects an RCPT path with an invalid domain" {
    try runSessionTest(
        &.{
            .{ .on_write = .{ .ok = .{ .info = "service is ready", .length = 512 } } },
            .{ .on_read = .{ .ok = "HELO example.com\r\n" } },
            .{ .on_write = .{ .ok = .{ .info = "HELO was accepted", .length = 512 } } },
            .{ .on_read = .{ .ok = "MAIL FROM:<sender@example.com>\r\n" } },
            .{ .on_write = .{ .ok = .{ .info = "MAIL was accepted", .length = 512 } } },
            .{ .on_read = .{ .ok = "RCPT TO:<recipient@example .com>\r\n" } },
            .{ .on_write = .{ .ok = .{ .info = "invalid RCPT was rejected", .length = 512 } } },
            .{ .on_read = .{ .ok = "RCPT TO:<recipient@example.com>\r\n" } },
            .{ .on_write = .{ .ok = .{ .info = "valid RCPT was accepted", .length = 512 } } },
            .{ .on_read = .{ .ok = "DATA\r\n" } },
            .{ .on_write = .{ .ok = .{ .info = "ready for message data", .length = 512 } } },
            .{ .on_read = .{ .ok = "message after invalid RCPT\r\n.\r\n" } },
            .{ .on_write = .{ .ok = .{ .info = "message was accepted", .length = 512 } } },
            .{ .on_read = .{ .ok = "QUIT\r\n" } },
            .{ .on_write = .{ .ok = .{ .info = "service is closing", .length = 512 } } },
        },
        &.{
            .service_ready,
            .action_ok,
            .action_ok,
            .syntax_error_in_parameters,
            .action_ok,
            .start_mail_input,
            .action_ok,
            .service_closing,
        },
    );
}

test "SMTP server replies 500 to QUIT with an argument" {
    try runSessionTest(
        &.{
            .{ .on_write = .{ .ok = .{ .info = "service is ready", .length = 512 } } },
            .{ .on_read = .{ .ok = "HELO example.com\r\n" } },
            .{ .on_write = .{ .ok = .{ .info = "HELO was accepted", .length = 512 } } },
            .{ .on_read = .{ .ok = "QUIT now\r\n" } },
            .{ .on_write = .{ .ok = .{ .info = "malformed QUIT was rejected", .length = 512 } } },
            .{ .on_read = .{ .ok = "QUIT\r\n" } },
            .{ .on_write = .{ .ok = .{ .info = "service is closing", .length = 512 } } },
        },
        &.{
            .service_ready,
            .action_ok,
            .syntax_error_command_unrecognized,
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

test "SMTP server rejects DATA before a recipient is specified" {
    try runSessionTest(
        &.{
            .{ .on_write = .{ .ok = .{ .info = "service is ready", .length = 512 } } },
            .{ .on_read = .{ .ok = "HELO example.com\r\n" } },
            .{ .on_write = .{ .ok = .{ .info = "greeting was accepted", .length = 512 } } },
            .{ .on_read = .{ .ok = "MAIL FROM:<sender@example.com>\r\n" } },
            .{ .on_write = .{ .ok = .{ .info = "sender was accepted", .length = 512 } } },
            .{ .on_read = .{ .ok = "DATA\r\n" } },
            .{ .on_write = .{ .ok = .{ .info = "bad command sequence", .length = 512 } } },
            .{ .on_read = .{ .ok = "QUIT\r\n" } },
            .{ .on_write = .{ .ok = .{ .info = "service is closing", .length = 512 } } },
        },
        &.{
            .service_ready,
            .action_ok,
            .action_ok,
            .bad_command_sequence,
            .service_closing,
        },
    );
}

test "SMTP server rejects RCPT before MAIL and remains usable" {
    try runSessionTest(
        &.{
            .{ .on_write = .{ .ok = .{ .info = "service is ready", .length = 512 } } },
            .{ .on_read = .{ .ok = "HELO example.com\r\n" } },
            .{ .on_write = .{ .ok = .{ .info = "greeting was accepted", .length = 512 } } },
            .{ .on_read = .{ .ok = "RCPT TO:<recipient@example.com>\r\n" } },
            .{ .on_write = .{ .ok = .{ .info = "bad command sequence", .length = 512 } } },
            .{ .on_read = .{ .ok = "MAIL FROM:<sender@example.com>\r\n" } },
            .{ .on_write = .{ .ok = .{ .info = "sender was accepted", .length = 512 } } },
            .{ .on_read = .{ .ok = "QUIT\r\n" } },
            .{ .on_write = .{ .ok = .{ .info = "service is closing", .length = 512 } } },
        },
        &.{
            .service_ready,
            .action_ok,
            .bad_command_sequence,
            .action_ok,
            .service_closing,
        },
    );
}

test "SMTP server can complete consecutive mail transactions" {
    try runSessionTest(
        &.{
            .{ .on_write = .{ .ok = .{ .info = "service is ready", .length = 512 } } },
            .{ .on_read = .{ .ok = "HELO example.com\r\n" } },
            .{ .on_write = .{ .ok = .{ .info = "greeting was accepted", .length = 512 } } },
            .{ .on_read = .{ .ok = "MAIL FROM:<sender@example.com>\r\n" } },
            .{ .on_write = .{ .ok = .{ .info = "sender was accepted", .length = 512 } } },
            .{ .on_read = .{ .ok = "RCPT TO:<first@example.com>\r\n" } },
            .{ .on_write = .{ .ok = .{ .info = "recipient was accepted", .length = 512 } } },
            .{ .on_read = .{ .ok = "DATA\r\n" } },
            .{ .on_write = .{ .ok = .{ .info = "ready for message data", .length = 512 } } },
            .{ .on_read = .{ .ok = "first\r\n.\r\n" } },
            .{ .on_write = .{ .ok = .{ .info = "message was accepted", .length = 512 } } },
            .{ .on_read = .{ .ok = "MAIL FROM:<sender@example.com>\r\n" } },
            .{ .on_write = .{ .ok = .{ .info = "sender was accepted", .length = 512 } } },
            .{ .on_read = .{ .ok = "RCPT TO:<second@example.com>\r\n" } },
            .{ .on_write = .{ .ok = .{ .info = "recipient was accepted", .length = 512 } } },
            .{ .on_read = .{ .ok = "DATA\r\n" } },
            .{ .on_write = .{ .ok = .{ .info = "ready for message data", .length = 512 } } },
            .{ .on_read = .{ .ok = "second\r\n.\r\n" } },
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
            .action_ok,
            .action_ok,
            .start_mail_input,
            .action_ok,
            .service_closing,
        },
    );
}

test "SMTP server rejects transaction commands before HELO and remains usable" {
    try runSessionTest(
        &.{
            .{ .on_write = .{ .ok = .{ .info = "service is ready", .length = 512 } } },
            .{ .on_read = .{ .ok = "MAIL FROM:<sender@example.com>\r\n" } },
            .{ .on_write = .{ .ok = .{ .info = "server reply", .length = 512 } } },
            .{ .on_read = .{ .ok = "RCPT TO:<recipient@example.com>\r\n" } },
            .{ .on_write = .{ .ok = .{ .info = "server reply", .length = 512 } } },
            .{ .on_read = .{ .ok = "DATA\r\n" } },
            .{ .on_write = .{ .ok = .{ .info = "server reply", .length = 512 } } },
            .{ .on_read = .{ .ok = "HELO example.com\r\n" } },
            .{ .on_write = .{ .ok = .{ .info = "server reply", .length = 512 } } },
            .{ .on_read = .{ .ok = "QUIT\r\n" } },
            .{ .on_write = .{ .ok = .{ .info = "server reply", .length = 512 } } },
        },
        &.{
            .service_ready,
            .bad_command_sequence,
            .bad_command_sequence,
            .bad_command_sequence,
            .action_ok,
            .service_closing,
        },
    );
}

test "SMTP server returns to the initial state after a successful later HELO" {
    try runSessionTest(
        &.{
            .{ .on_write = .{ .ok = .{ .info = "service is ready", .length = 512 } } },
            .{ .on_read = .{ .ok = "HELO first.example\r\n" } },
            .{ .on_write = .{ .ok = .{ .info = "server reply", .length = 512 } } },
            .{ .on_read = .{ .ok = "MAIL FROM:<sender@example.com>\r\n" } },
            .{ .on_write = .{ .ok = .{ .info = "server reply", .length = 512 } } },
            .{ .on_read = .{ .ok = "RCPT TO:<first@example.com>\r\n" } },
            .{ .on_write = .{ .ok = .{ .info = "server reply", .length = 512 } } },
            .{ .on_read = .{ .ok = "HELO replacement.example\r\n" } },
            .{ .on_write = .{ .ok = .{ .info = "server reply", .length = 512 } } },
            .{ .on_read = .{ .ok = "DATA\r\n" } },
            .{ .on_write = .{ .ok = .{ .info = "server reply", .length = 512 } } },
            .{ .on_read = .{ .ok = "MAIL FROM:<sender@example.com>\r\n" } },
            .{ .on_write = .{ .ok = .{ .info = "server reply", .length = 512 } } },
            .{ .on_read = .{ .ok = "RCPT TO:<second@example.com>\r\n" } },
            .{ .on_write = .{ .ok = .{ .info = "server reply", .length = 512 } } },
            .{ .on_read = .{ .ok = "DATA\r\n" } },
            .{ .on_write = .{ .ok = .{ .info = "server reply", .length = 512 } } },
            .{ .on_read = .{ .ok = "message after a second HELO\r\n.\r\n" } },
            .{ .on_write = .{ .ok = .{ .info = "server reply", .length = 512 } } },
            .{ .on_read = .{ .ok = "QUIT\r\n" } },
            .{ .on_write = .{ .ok = .{ .info = "server reply", .length = 512 } } },
        },
        &.{
            .service_ready,
            .action_ok,
            .action_ok,
            .action_ok,
            .action_ok,
            .bad_command_sequence,
            .action_ok,
            .action_ok,
            .start_mail_input,
            .action_ok,
            .service_closing,
        },
    );
}

test "SMTP server requires a recipient before DATA and retains the transaction" {
    try runSessionTest(
        &.{
            .{ .on_write = .{ .ok = .{ .info = "service is ready", .length = 512 } } },
            .{ .on_read = .{ .ok = "HELO example.com\r\n" } },
            .{ .on_write = .{ .ok = .{ .info = "server reply", .length = 512 } } },
            .{ .on_read = .{ .ok = "MAIL FROM:<sender@example.com>\r\n" } },
            .{ .on_write = .{ .ok = .{ .info = "server reply", .length = 512 } } },
            .{ .on_read = .{ .ok = "DATA\r\n" } },
            .{ .on_write = .{ .ok = .{ .info = "server reply", .length = 512 } } },
            .{ .on_read = .{ .ok = "RCPT TO:<recipient@example.com>\r\n" } },
            .{ .on_write = .{ .ok = .{ .info = "server reply", .length = 512 } } },
            .{ .on_read = .{ .ok = "DATA\r\n" } },
            .{ .on_write = .{ .ok = .{ .info = "server reply", .length = 512 } } },
            .{ .on_read = .{ .ok = "message after rejected DATA\r\n.\r\n" } },
            .{ .on_write = .{ .ok = .{ .info = "server reply", .length = 512 } } },
            .{ .on_read = .{ .ok = "QUIT\r\n" } },
            .{ .on_write = .{ .ok = .{ .info = "server reply", .length = 512 } } },
        },
        &.{
            .service_ready,
            .action_ok,
            .action_ok,
            .bad_command_sequence,
            .action_ok,
            .start_mail_input,
            .action_ok,
            .service_closing,
        },
    );
}

test "SMTP server accepts QUIT with an open MAIL transaction" {
    try runSessionTest(
        &.{
            .{ .on_write = .{ .ok = .{ .info = "service is ready", .length = 512 } } },
            .{ .on_read = .{ .ok = "HELO example.com\r\n" } },
            .{ .on_write = .{ .ok = .{ .info = "server reply", .length = 512 } } },
            .{ .on_read = .{ .ok = "MAIL FROM:<sender@example.com>\r\n" } },
            .{ .on_write = .{ .ok = .{ .info = "server reply", .length = 512 } } },
            .{ .on_read = .{ .ok = "QUIT\r\n" } },
            .{ .on_write = .{ .ok = .{ .info = "server reply", .length = 512 } } },
        },
        &.{
            .service_ready,
            .action_ok,
            .action_ok,
            .service_closing,
        },
    );
}

test "SMTP server accepts QUIT after a recipient" {
    try runSessionTest(
        &.{
            .{ .on_write = .{ .ok = .{ .info = "service is ready", .length = 512 } } },
            .{ .on_read = .{ .ok = "HELO example.com\r\n" } },
            .{ .on_write = .{ .ok = .{ .info = "server reply", .length = 512 } } },
            .{ .on_read = .{ .ok = "MAIL FROM:<sender@example.com>\r\n" } },
            .{ .on_write = .{ .ok = .{ .info = "server reply", .length = 512 } } },
            .{ .on_read = .{ .ok = "RCPT TO:<recipient@example.com>\r\n" } },
            .{ .on_write = .{ .ok = .{ .info = "server reply", .length = 512 } } },
            .{ .on_read = .{ .ok = "QUIT\r\n" } },
            .{ .on_write = .{ .ok = .{ .info = "server reply", .length = 512 } } },
        },
        &.{
            .service_ready,
            .action_ok,
            .action_ok,
            .action_ok,
            .service_closing,
        },
    );
}

test "SMTP server reports parameter errors and preserves the current state" {
    try runSessionTest(
        &.{
            .{ .on_write = .{ .ok = .{ .info = "service is ready", .length = 512 } } },
            .{ .on_read = .{ .ok = "HELO example.com\r\n" } },
            .{ .on_write = .{ .ok = .{ .info = "server reply", .length = 512 } } },
            .{ .on_read = .{ .ok = "MAIL FROM:sender@example.com\r\n" } },
            .{ .on_write = .{ .ok = .{ .info = "server reply", .length = 512 } } },
            .{ .on_read = .{ .ok = "MAIL FROM:<sender@example.com>\r\n" } },
            .{ .on_write = .{ .ok = .{ .info = "server reply", .length = 512 } } },
            .{ .on_read = .{ .ok = "RCPT TO:recipient@example.com\r\n" } },
            .{ .on_write = .{ .ok = .{ .info = "server reply", .length = 512 } } },
            .{ .on_read = .{ .ok = "RCPT TO:<recipient@example.com>\r\n" } },
            .{ .on_write = .{ .ok = .{ .info = "server reply", .length = 512 } } },
            .{ .on_read = .{ .ok = "DATA\r\n" } },
            .{ .on_write = .{ .ok = .{ .info = "server reply", .length = 512 } } },
            .{ .on_read = .{ .ok = "message after parameter errors\r\n.\r\n" } },
            .{ .on_write = .{ .ok = .{ .info = "server reply", .length = 512 } } },
            .{ .on_read = .{ .ok = "QUIT\r\n" } },
            .{ .on_write = .{ .ok = .{ .info = "server reply", .length = 512 } } },
        },
        &.{
            .service_ready,
            .action_ok,
            .syntax_error_in_parameters,
            .action_ok,
            .syntax_error_in_parameters,
            .action_ok,
            .start_mail_input,
            .action_ok,
            .service_closing,
        },
    );
}

test "SMTP server distinguishes unknown and unimplemented commands" {
    try runSessionTest(
        &.{
            .{ .on_write = .{ .ok = .{ .info = "service is ready", .length = 512 } } },
            .{ .on_read = .{ .ok = "WIZZ\r\n" } },
            .{ .on_write = .{ .ok = .{ .info = "server reply", .length = 512 } } },
            .{ .on_read = .{ .ok = "HELO example.com\r\n" } },
            .{ .on_write = .{ .ok = .{ .info = "server reply", .length = 512 } } },
            .{ .on_read = .{ .ok = "VRFY postmaster\r\n" } },
            .{ .on_write = .{ .ok = .{ .info = "server reply", .length = 512 } } },
            .{ .on_read = .{ .ok = "QUIT\r\n" } },
            .{ .on_write = .{ .ok = .{ .info = "server reply", .length = 512 } } },
        },
        &.{
            .service_ready,
            .syntax_error_command_unrecognized,
            .action_ok,
            .command_not_implemented,
            .service_closing,
        },
    );
}

test "SMTP server supports HELP without changing the transaction state" {
    try runSessionTest(
        &.{
            .{ .on_write = .{ .ok = .{ .info = "service is ready", .length = 512 } } },
            .{ .on_read = .{ .ok = "HELO example.com\r\n" } },
            .{ .on_write = .{ .ok = .{ .info = "server reply", .length = 512 } } },
            .{ .on_read = .{ .ok = "HELP\r\n" } },
            .{ .on_write = .{ .ok = .{ .info = "server reply", .length = 512 } } },
            .{ .on_read = .{ .ok = "MAIL FROM:<sender@example.com>\r\n" } },
            .{ .on_write = .{ .ok = .{ .info = "server reply", .length = 512 } } },
            .{ .on_read = .{ .ok = "RCPT TO:<recipient@example.com>\r\n" } },
            .{ .on_write = .{ .ok = .{ .info = "server reply", .length = 512 } } },
            .{ .on_read = .{ .ok = "DATA\r\n" } },
            .{ .on_write = .{ .ok = .{ .info = "server reply", .length = 512 } } },
            .{ .on_read = .{ .ok = "message after HELP\r\n.\r\n" } },
            .{ .on_write = .{ .ok = .{ .info = "server reply", .length = 512 } } },
            .{ .on_read = .{ .ok = "QUIT\r\n" } },
            .{ .on_write = .{ .ok = .{ .info = "server reply", .length = 512 } } },
        },
        &.{
            .service_ready,
            .action_ok,
            .help_message,
            .action_ok,
            .action_ok,
            .start_mail_input,
            .action_ok,
            .service_closing,
        },
    );
}

test "SMTP server RSET aborts the transaction and keeps the session open" {
    try runSessionTest(
        &.{
            .{ .on_write = .{ .ok = .{ .info = "service is ready", .length = 512 } } },
            .{ .on_read = .{ .ok = "HELO example.com\r\n" } },
            .{ .on_write = .{ .ok = .{ .info = "server reply", .length = 512 } } },
            .{ .on_read = .{ .ok = "MAIL FROM:<sender@example.com>\r\n" } },
            .{ .on_write = .{ .ok = .{ .info = "server reply", .length = 512 } } },
            .{ .on_read = .{ .ok = "RCPT TO:<discarded@example.com>\r\n" } },
            .{ .on_write = .{ .ok = .{ .info = "server reply", .length = 512 } } },
            .{ .on_read = .{ .ok = "RSET\r\n" } },
            .{ .on_write = .{ .ok = .{ .info = "server reply", .length = 512 } } },
            .{ .on_read = .{ .ok = "DATA\r\n" } },
            .{ .on_write = .{ .ok = .{ .info = "server reply", .length = 512 } } },
            .{ .on_read = .{ .ok = "MAIL FROM:<sender@example.com>\r\n" } },
            .{ .on_write = .{ .ok = .{ .info = "server reply", .length = 512 } } },
            .{ .on_read = .{ .ok = "RCPT TO:<recipient@example.com>\r\n" } },
            .{ .on_write = .{ .ok = .{ .info = "server reply", .length = 512 } } },
            .{ .on_read = .{ .ok = "DATA\r\n" } },
            .{ .on_write = .{ .ok = .{ .info = "server reply", .length = 512 } } },
            .{ .on_read = .{ .ok = "message after RSET\r\n.\r\n" } },
            .{ .on_write = .{ .ok = .{ .info = "server reply", .length = 512 } } },
            .{ .on_read = .{ .ok = "QUIT\r\n" } },
            .{ .on_write = .{ .ok = .{ .info = "server reply", .length = 512 } } },
        },
        &.{
            .service_ready,
            .action_ok,
            .action_ok,
            .action_ok,
            .action_ok,
            .bad_command_sequence,
            .action_ok,
            .action_ok,
            .start_mail_input,
            .action_ok,
            .service_closing,
        },
    );
}

test "SMTP server accepts case-insensitive commands and command arguments" {
    try runSessionTest(
        &.{
            .{ .on_write = .{ .ok = .{ .info = "service is ready", .length = 512 } } },
            .{ .on_read = .{ .ok = "hElO example.com\r\n" } },
            .{ .on_write = .{ .ok = .{ .info = "server reply", .length = 512 } } },
            .{ .on_read = .{ .ok = "mAiL fRoM:<sender@example.com>\r\n" } },
            .{ .on_write = .{ .ok = .{ .info = "server reply", .length = 512 } } },
            .{ .on_read = .{ .ok = "rCpT tO:<recipient@example.com>\r\n" } },
            .{ .on_write = .{ .ok = .{ .info = "server reply", .length = 512 } } },
            .{ .on_read = .{ .ok = "dAtA\r\n" } },
            .{ .on_write = .{ .ok = .{ .info = "server reply", .length = 512 } } },
            .{ .on_read = .{ .ok = "mixed-case transaction\r\n.\r\n" } },
            .{ .on_write = .{ .ok = .{ .info = "server reply", .length = 512 } } },
            .{ .on_read = .{ .ok = "qUiT\r\n" } },
            .{ .on_write = .{ .ok = .{ .info = "server reply", .length = 512 } } },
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

test "SMTP server handles fragmented commands and a split DATA terminator" {
    try runSessionTest(
        &.{
            .{ .on_write = .{ .ok = .{ .info = "service is ready", .length = 512 } } },
            .{ .on_read = .{ .ok = "HELO exa" } },
            .{ .on_read = .{ .ok = "mple.com\r\n" } },
            .{ .on_write = .{ .ok = .{ .info = "greeting was accepted", .length = 512 } } },
            .{ .on_read = .{ .ok = "MAIL FROM:<sender@" } },
            .{ .on_read = .{ .ok = "example.com>\r\n" } },
            .{ .on_write = .{ .ok = .{ .info = "sender was accepted", .length = 512 } } },
            .{ .on_read = .{ .ok = "RCPT TO:<recipient@example.com>\r\n" } },
            .{ .on_write = .{ .ok = .{ .info = "recipient was accepted", .length = 512 } } },
            .{ .on_read = .{ .ok = "DATA\r\n" } },
            .{ .on_write = .{ .ok = .{ .info = "ready for message data", .length = 512 } } },
            .{ .on_read = .{ .ok = "Subject: fragmented\r\n\r\nbody\r\n." } },
            .{ .on_read = .{ .ok = "\r\n" } },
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

test "SMTP server does not reuse a previous DATA terminator" {
    try runSessionTest(
        &.{
            .{ .on_write = .{ .ok = .{ .info = "service is ready", .length = 512 } } },
            .{ .on_read = .{ .ok = "HELO example.com\r\n" } },
            .{ .on_write = .{ .ok = .{ .info = "greeting was accepted", .length = 512 } } },
            .{ .on_read = .{ .ok = "MAIL FROM:<sender@example.com>\r\n" } },
            .{ .on_write = .{ .ok = .{ .info = "sender was accepted", .length = 512 } } },
            .{ .on_read = .{ .ok = "RCPT TO:<first@example.com>\r\n" } },
            .{ .on_write = .{ .ok = .{ .info = "recipient was accepted", .length = 512 } } },
            .{ .on_read = .{ .ok = "DATA\r\n" } },
            .{ .on_write = .{ .ok = .{ .info = "ready for message data", .length = 512 } } },
            .{ .on_read = .{ .ok = "first message\r\n.\r\n" } },
            .{ .on_write = .{ .ok = .{ .info = "first message was accepted", .length = 512 } } },
            .{ .on_read = .{ .ok = "MAIL FROM:<sender@example.com>\r\n" } },
            .{ .on_write = .{ .ok = .{ .info = "sender was accepted", .length = 512 } } },
            .{ .on_read = .{ .ok = "RCPT TO:<second@example.com>\r\n" } },
            .{ .on_write = .{ .ok = .{ .info = "recipient was accepted", .length = 512 } } },
            .{ .on_read = .{ .ok = "DATA\r\n" } },
            .{ .on_write = .{ .ok = .{ .info = "ready for message data", .length = 512 } } },
            .{ .on_read = .{ .ok = "x" } },
            .{ .on_read = .{ .ok = "\r\n.\r\n" } },
            .{ .on_write = .{ .ok = .{ .info = "second message was accepted", .length = 512 } } },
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
            .action_ok,
            .action_ok,
            .start_mail_input,
            .action_ok,
            .service_closing,
        },
    );
}
