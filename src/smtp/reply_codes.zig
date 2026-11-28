// Reply codes can be found here:
// https://www.rfc-editor.org/info/rfc821/#page-35
pub const ReplyCodes = enum(u16) {
    /// System status, or system help reply
    system_status = 211,
    /// Help message
    /// [Information on how to use the receiver or the meaning of a
    /// particular non-standard command; this reply is useful only
    /// to the human user]
    help_message = 214,
    /// <domain> Service ready
    service_ready = 220,
    /// <domain> Service closing transmission channel
    service_closing = 221,
    /// Requested mail action okay, completed
    action_ok = 250,

    /// Start mail input; end with <CRLF>.<CRLF>
    start_mail_input = 354,

    /// <domain> Service not available, closing transmission channel
    /// [This may be a reply to any command if the service knows it
    /// must shut down]
    service_not_available = 421,
    /// Requested mail action not taken: mailbox unavailable
    /// [E.g., mailbox busy]
    mailbox_busy = 450,
    /// Requested action aborted: local error in processing
    local_error_in_processing = 451,
    /// Requested action not taken: insufficient system storage
    insufficient_system_storage = 452,

    /// Syntax error, command unrecognized
    /// [This may include errors such as command line too long]
    syntax_error_command_unrecognized = 500,
    /// Syntax error in parameters or arguments
    syntax_error_in_parameters = 501,
    /// Command not implemented
    command_not_implemented = 502,
    /// Bad sequence of commands
    bad_command_sequence = 503,
    /// Command parameter not implemented
    parameter_not_implemented = 504,
    /// Requested action not taken: mailbox unavailable
    /// [E.g., mailbox not found, no access]
    mailbox_unavailable = 550,
    /// Requested action not taken: mailbox name not allowed
    /// [E.g., mailbox syntax incorrect]
    mailbox_name_not_allowed = 553,
    /// Transaction failed
    transaction_failed = 554,
};
