const std = @import("std");
const Mock = @import("mock").Mock;

const command = @import("command.zig");
const Command = command.Command;
const CommandType = command.CommandType;

const User = @import("user.zig");

const ReplyCodes = @import("reply_codes.zig").ReplyCodes;

// https://www.rfc-editor.org/info/rfc821/#page-42
const max_command_len = 512;
const max_reply_len = 512;

// Specification says min max is 1000, but it doesn't count for the transparency periods.
// Example:
//..<CRLF>
//..<CRLF>
//..<CRLF>
//.<CRLF>
// Would have 12 characters, but by spec actually 15.
// We can use this function to see proportion of counted characters to all characters (worst case: all dots).
// f(x) = (x × (3) + (3)) / (x × (4) + (3))
// (lim x->inf = 3/4)
// At 1000 only ~ 0.75% counted.
// So to account for the whole we could do (1000 / 0.75) ~= 1333.33..
// But for safety will do (1000 / (2/3)) = 1500
const max_text_len = 1500;
const max_recipients_len = 100;

// FIXME: Change localhost to the actuall domain
const domain = "localhost";

commad_line: [max_command_len]u8 = @splat(0),
reply_line: [max_reply_len]u8 = @splat(0),
text_line: [max_text_len]u8 = @splat(0),
recipients_buffer: [max_recipients_len]User = @splat(.{}),
socket: Mock.Socket,

const Self = @This();

pub fn deinit(self: *Self, mock: Mock) void {
    self.socket.close(mock);
}

pub fn serve(self: *Self, mock: Mock) !void {
    try self.reply(mock, "{s} Service ready", .{ ReplyCodes.service_ready, domain });

    initial: switch (try self.readCommand(mock)) {
        .HELO => |client_domain| {
            try self.reply(mock, "Requested mail action succesfull", .{ReplyCodes.action_ok});

            helo: switch (try self.readCommand(mock)) {
                .MAIL => |reverse_path| {
                    try self.reply(mock, "Requested mail action succesfull", .{ReplyCodes.action_ok});

                    _ = reverse_path;

                    self.recipients_buffer = @splat(.{});
                    var repcients: std.ArrayList(User) = .initBuffer(&self.recipients_buffer);

                    mail: switch (try self.readCommand(mock)) {
                        .RCPT => |forward_path| {
                            try self.reply(mock, "Requested mail action succesfull", .{ReplyCodes.action_ok});

                            // FIXME: CHECK THAT THE DOMAIN MATCHES OURS AND THAT WE HAVE THE USER IN OUR MAILBOX
                            // FIXME: CHECK THAT THE DOMAIN MATCHES OURS!
                            repcients.appendBounded(forward_path.user) catch {
                                try self.reply(mock, "Too many recipients", .{ReplyCodes.insufficient_system_storage});
                            };

                            continue :mail try self.readCommand(mock);
                        },
                        .DATA => {
                            if (repcients.items.len == 0) {
                                try self.reply(mock, "Bad sequence of commands", .{ReplyCodes.bad_command_sequence});
                                continue :mail try self.readCommand(mock);
                            }

                            try self.reply(mock, "Start mail input", .{ReplyCodes.start_mail_input});

                            self.text_line = @splat(0);

                            const length: usize = init: {
                                var buffer: []u8 = self.text_line[0..];
                                var length: usize = 0;

                                // FIXME: ADD MAX ITERATION COUNT
                                while (true) {
                                    if (1400 <= length) {
                                        // FIXME: TOO MUCH DATA.
                                    }

                                    const read = try self.socket.read(mock, buffer);

                                    // We do this because there is no way of knowing when the end sequence happens.
                                    // FIXME: THIS ISN'T DONE!
                                    if (std.mem.find(u8, &self.text_line, &.{ '\r', '\n', '.', '\r', '\n' })) |end| {
                                        break :init end;
                                    }

                                    length += read;
                                    buffer = self.text_line[length..];
                                }
                            };

                            const data = init: {
                                var move: usize = 0;
                                var state: enum {
                                    none,
                                    @"\r",
                                    @"\r\n",
                                } = .none;

                                var i: usize = 0;
                                while (i + move < length) {
                                    switch (self.text_line[i]) {
                                        '\r' => state = .@"\r",
                                        '\n' => state = switch (state) {
                                            .@"\r" => .@"\r\n",
                                            else => .none,
                                        },
                                        '.' => {
                                            defer state = .none;

                                            switch (state) {
                                                .@"\r\n" => {
                                                    move += 1;
                                                    continue;
                                                },
                                                else => {},
                                            }
                                        },
                                        else => {},
                                    }

                                    self.text_line[i] = self.text_line[i + move];
                                    i += 1;
                                }

                                break :init self.text_line[0 .. length - move];
                            };

                            try self.reply(mock, "Requested mail action succesfull", .{ReplyCodes.action_ok});

                            _ = data;

                            continue :helo try self.readCommand(mock);
                        },
                        .RSET => {
                            continue :initial .{ .HELO = client_domain };
                        },
                        .HELO => |new_client_domain| {
                            continue :initial .{ .HELO = new_client_domain };
                        },
                        .QUIT => {
                            try self.reply(mock, "{s} Service closing transmission channel", .{ ReplyCodes.service_closing, domain });
                        },
                        .HELP => |help| {
                            if (help) |topic| {
                                if (topic) |valid| {
                                    switch (valid) {
                                        .HELO => try self.reply(mock, "HELO <domain> identifies the sending host", .{ReplyCodes.help_message}),
                                        .MAIL => try self.reply(mock, "MAIL FROM:<reverse-path> starts a mail transaction", .{ReplyCodes.help_message}),
                                        .RCPT => try self.reply(mock, "RCPT TO:<forward-path> adds a recipient", .{ReplyCodes.help_message}),
                                        .DATA => try self.reply(mock, "DATA starts message input; end with <CRLF>.<CRLF>", .{ReplyCodes.help_message}),
                                        .RSET => try self.reply(mock, "RSET aborts the current mail transaction", .{ReplyCodes.help_message}),
                                        .HELP => try self.reply(mock, "HELP [command] displays command help", .{ReplyCodes.help_message}),
                                        .QUIT => try self.reply(mock, "QUIT closes the transmission channel", .{ReplyCodes.help_message}),
                                        else => try self.reply(mock, "{s} is not implemented", .{ ReplyCodes.help_message, @tagName(valid) }),
                                    }
                                } else |_| {
                                    try self.reply(mock, "Unknown command; use HELP for supported commands", .{ReplyCodes.help_message});
                                }
                            } else {
                                try self.reply(mock, "Supported commands: HELO MAIL RCPT DATA RSET HELP QUIT", .{ReplyCodes.help_message});
                            }

                            continue :mail try self.readCommand(mock);
                        },
                        else => {
                            try self.reply(mock, "Bad sequence of commands", .{ReplyCodes.bad_command_sequence});

                            continue :mail try self.readCommand(mock);
                        },
                    }
                },
                .HELO => |new_client_domain| {
                    continue :initial .{ .HELO = new_client_domain };
                },
                .QUIT => {
                    try self.reply(mock, "{s} Service closing transmission channel", .{ ReplyCodes.service_closing, domain });
                },
                .HELP => |help| {
                    if (help) |topic| {
                        if (topic) |valid| {
                            switch (valid) {
                                .HELO => try self.reply(mock, "HELO <domain> identifies the sending host", .{ReplyCodes.help_message}),
                                .MAIL => try self.reply(mock, "MAIL FROM:<reverse-path> starts a mail transaction", .{ReplyCodes.help_message}),
                                .RCPT => try self.reply(mock, "RCPT TO:<forward-path> adds a recipient", .{ReplyCodes.help_message}),
                                .DATA => try self.reply(mock, "DATA starts message input; end with <CRLF>.<CRLF>", .{ReplyCodes.help_message}),
                                .RSET => try self.reply(mock, "RSET aborts the current mail transaction", .{ReplyCodes.help_message}),
                                .HELP => try self.reply(mock, "HELP [command] displays command help", .{ReplyCodes.help_message}),
                                .QUIT => try self.reply(mock, "QUIT closes the transmission channel", .{ReplyCodes.help_message}),
                                else => try self.reply(mock, "{s} is not implemented", .{ ReplyCodes.help_message, @tagName(valid) }),
                            }
                        } else |_| {
                            try self.reply(mock, "Unknown command; use HELP for supported commands", .{ReplyCodes.help_message});
                        }
                    } else {
                        try self.reply(mock, "Supported commands: HELO MAIL RCPT DATA RSET HELP QUIT", .{ReplyCodes.help_message});
                    }

                    continue :helo try self.readCommand(mock);
                },
                else => {
                    try self.reply(mock, "Bad sequence of commands", .{ReplyCodes.bad_command_sequence});

                    continue :helo try self.readCommand(mock);
                },
            }
        },
        .QUIT => {
            try self.reply(mock, "{s} Service closing transmission channel", .{ ReplyCodes.service_closing, domain });
        },
        .HELP => |help| {
            if (help) |topic| {
                if (topic) |valid| {
                    switch (valid) {
                        .HELO => try self.reply(mock, "HELO <domain> identifies the sending host", .{ReplyCodes.help_message}),
                        .MAIL => try self.reply(mock, "MAIL FROM:<reverse-path> starts a mail transaction", .{ReplyCodes.help_message}),
                        .RCPT => try self.reply(mock, "RCPT TO:<forward-path> adds a recipient", .{ReplyCodes.help_message}),
                        .DATA => try self.reply(mock, "DATA starts message input; end with <CRLF>.<CRLF>", .{ReplyCodes.help_message}),
                        .RSET => try self.reply(mock, "RSET aborts the current mail transaction", .{ReplyCodes.help_message}),
                        .HELP => try self.reply(mock, "HELP [command] displays command help", .{ReplyCodes.help_message}),
                        .QUIT => try self.reply(mock, "QUIT closes the transmission channel", .{ReplyCodes.help_message}),
                        else => try self.reply(mock, "{s} is not implemented", .{ ReplyCodes.help_message, @tagName(valid) }),
                    }
                } else |_| {
                    try self.reply(mock, "Unknown command; use HELP for supported commands", .{ReplyCodes.help_message});
                }
            } else {
                try self.reply(mock, "Supported commands: HELO MAIL RCPT DATA RSET HELP QUIT", .{ReplyCodes.help_message});
            }

            continue :initial try self.readCommand(mock);
        },
        else => {
            try self.reply(mock, "Bad sequence of commands", .{ReplyCodes.bad_command_sequence});

            continue :initial try self.readCommand(mock);
        },
    }
}

/// Writes the message to the socket, adds fromatting for reply code and appends <CRLF> to the end.
pub fn reply(self: *Self, mock: Mock, comptime format: []const u8, args: anytype) !void {
    self.reply_line = @splat(0);

    const slice = std.mem.print(&self.reply_line, "{d} " ++ format ++ .{ '\r', '\n' }, args) catch unreachable;
    const write = try self.socket.write(mock, slice);
    if (write != slice.len)
        return error.WriteShort;
}

pub fn readCommand(self: *Self, mock: Mock) !Command {
    while (true) {
        self.commad_line = @splat(0);

        const input: []const u8 = init: {
            var buffer: []u8 = self.commad_line[0..];
            var length: usize = 0;

            // FIXME: MAX ITERATION COUNT
            // FIXME: IF BUFFER IS FULL AND NO END FOUND RETURN ERROR!
            while (true) {
                const read = try self.socket.read(mock, buffer);

                if (std.mem.find(u8, &self.commad_line, &.{ '\r', '\n' })) |end|
                    break :init self.commad_line[0 .. end + (.{ '\r', '\n' }).len];

                length += read;
                buffer = self.commad_line[length..];
            }
        };

        return Command.parse(input) catch |err| switch (err) {
            error.UnimplementedCommand => {
                try self.reply(mock, "Command not implemented", .{
                    ReplyCodes.command_not_implemented,
                });

                continue;
            },
            error.InvalidCommand => {
                try self.reply(mock, "Syntax error, command unrecognized", .{
                    ReplyCodes.syntax_error_command_unrecognized,
                });

                continue;
            },
            error.SyntaxError, error.NoSeperator => {
                try self.reply(mock, "Syntax error in parameters or arguments", .{
                    ReplyCodes.syntax_error_in_parameters,
                });

                continue;
            },
        };
    }
}
