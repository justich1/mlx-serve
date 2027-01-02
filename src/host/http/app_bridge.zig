//! Dedicated, authenticated relay to the native application's loopback listener.
const std = @import("std");
const builtin = @import("builtin");
const Conn = @import("conn.zig").Conn;
const lan = @import("../lan/lan.zig");
const sendError = @import("errors.zig").sendErrorResponse;
const monoMs = @import("../../sdk/util/crt.zig").monotonicMs;

pub const max_body = 64 * 1024;
pub const max_turn_body = 12 * 1024 * 1024;
pub const max_head = 16 * 1024;

pub fn ownsPath(path: []const u8) bool {
    return std.mem.startsWith(u8, path, "/app/v1/");
}

pub fn bodyLimit(path: []const u8) usize {
    if (std.mem.startsWith(u8, path, "/app/v1/chats/") and std.mem.endsWith(u8, path, "/turns") and allowed("POST", path)) return max_turn_body;
    return max_body;
}

fn eq(a: []const u8, b: []const u8) bool {
    return std.mem.eql(u8, a, b);
}

fn hexDigit(c: u8) bool {
    return (c >= '0' and c <= '9') or (c >= 'a' and c <= 'f') or (c >= 'A' and c <= 'F');
}

fn hex(value: []const u8) bool {
    for (value) |c| if (!hexDigit(c)) return false;
    return true;
}

fn uuid(value: []const u8) bool {
    if (value.len != 36) return false;
    for (value, 0..) |c, i| {
        if (i == 8 or i == 13 or i == 18 or i == 23) {
            if (c != '-') return false;
        } else if (!hexDigit(c)) return false;
    }
    return true;
}

/// Only the documented native routes cross the process boundary.
fn allowed(method: []const u8, path: []const u8) bool {
    if (!ownsPath(path)) return false;
    const tail = path["/app/v1/".len..];
    const get = eq(method, "GET") or eq(method, "OPTIONS");
    const post = eq(method, "POST") or eq(method, "OPTIONS");
    if (eq(tail, "chats")) return get or post;
    if (eq(tail, "models") or eq(tail, "processes")) return get;
    if (eq(tail, "models/select") or eq(tail, "auth/login") or eq(tail, "auth/logout")) return post;
    if (eq(tail, "capabilities") or eq(tail, "agents") or eq(tail, "library")) return get;
    var parts = std.mem.splitScalar(u8, tail, '/');
    const kind = parts.next() orelse return false;
    const id = parts.next() orelse return false;
    const action = parts.next();
    if (parts.next() != null) return false;
    if (eq(kind, "library")) return id.len == 64 and hex(id) and (if (action) |a| post and eq(a, "trash") else get);
    if (!uuid(id)) return false;
    if (eq(kind, "approvals")) return post and action == null;
    if (!eq(kind, "chats")) return false;
    if (action) |a| return (get and eq(a, "state")) or (post and (eq(a, "turns") or eq(a, "stop") or eq(a, "rename") or eq(a, "delete")));
    return get;
}

/// Reject duplicate or control-bearing values in the headers we consume.
fn uniqueHeader(headers: []const u8, name: []const u8) !?[]const u8 {
    var value: ?[]const u8 = null;
    var lines = std.mem.splitSequence(u8, headers, "\r\n");
    _ = lines.next();
    while (lines.next()) |line| {
        const colon = std.mem.indexOfScalar(u8, line, ':') orelse continue;
        if (!std.ascii.eqlIgnoreCase(line[0..colon], name)) continue;
        if (value != null) return error.InvalidRequest;
        const v = std.mem.trim(u8, line[colon + 1 ..], " \t");
        for (v) |c| if (c < 0x20 or c == 0x7f) return error.InvalidRequest;
        value = v;
    }
    return value;
}

fn buildHead(buf: []u8, method: []const u8, path: []const u8, headers: []const u8, body_len: usize) ![]const u8 {
    if (!allowed(method, path)) return error.UnknownRoute;
    if (body_len > bodyLimit(path)) return error.TooLarge;
    if ((try uniqueHeader(headers, "transfer-encoding")) != null) return error.InvalidRequest;
    const declared = if (try uniqueHeader(headers, "content-length")) |n|
        std.fmt.parseInt(usize, n, 10) catch return error.InvalidRequest
    else
        0;
    if (declared != body_len or (!eq(method, "POST") and body_len != 0)) return error.InvalidRequest;
    if (eq(method, "POST") and !eq((try uniqueHeader(headers, "content-type")) orelse "", "application/json"))
        return error.InvalidRequest;
    const key = (try uniqueHeader(headers, "x-app-bridge-key")) orelse "";
    if (!eq(method, "OPTIONS") and !(eq(method, "POST") and eq(path, "/app/v1/auth/login")) and (key.len != 64 or !hex(key))) return error.Unauthorized;
    const origin = (try uniqueHeader(headers, "origin")) orelse "";
    if (eq(method, "OPTIONS") and origin.len == 0) return error.InvalidRequest;

    // Never pass proxy credentials, inference keys, forwarded information or cookies to the app.
    return std.fmt.bufPrint(buf,
        "{s} {s} HTTP/1.1\r\nHost: 127.0.0.1:11235\r\nConnection: close\r\n" ++
        "Content-Type: application/json\r\nContent-Length: {d}\r\nX-App-Bridge-Key: {s}\r\n{f}\r\n",
        .{ method, path, body_len, key, OriginLine{ .origin = origin } },
    );
}

const OriginLine = struct {
    origin: []const u8,
    pub fn format(self: OriginLine, w: *std.Io.Writer) std.Io.Writer.Error!void {
        if (self.origin.len != 0) try w.print("Origin: {s}\r\n", .{self.origin});
    }
};

pub fn handle(allocator: std.mem.Allocator, conn: *Conn, method: []const u8, path: []const u8, headers: []const u8, body: []const u8) !void {
    var head_buf: [max_head]u8 = undefined;
    const head = buildHead(&head_buf, method, path, headers, body.len) catch |err| {
        return switch (err) {
            error.UnknownRoute => sendError(allocator, conn, "404 Not Found", "not_found", "Unknown App Bridge endpoint", 404),
            error.TooLarge => sendError(allocator, conn, "413 Payload Too Large", "invalid_request_error", "App Bridge request exceeds the route size limit", 413),
            error.Unauthorized => sendError(allocator, conn, "401 Unauthorized", "authentication_error", "Missing or invalid App Bridge key", 401),
            else => sendError(allocator, conn, "400 Bad Request", "invalid_request_error", "Invalid App Bridge request", 400),
        };
    };
    relay(conn, head, body) catch {
        try sendError(allocator, conn, "503 Service Unavailable", "app_bridge_unavailable", "Native App Bridge is unavailable; enable it and open the Mac application", 503);
    };
}

fn writeAll(fd: std.c.fd_t, data: []const u8) !void {
    var offset: usize = 0;
    while (offset < data.len) {
        const n = std.c.send(fd, data[offset..].ptr, data.len - offset, std.posix.MSG.NOSIGNAL);
        if (n <= 0) return error.Unavailable;
        offset += @intCast(n);
    }
}

/// Read a complete response head before forwarding; stream the length-framed body without
/// allocating file-sized buffers. Errors after the first write must not append another HTTP reply.
fn relay(conn: *Conn, head: []const u8, body: []const u8) !void {
    if (comptime !builtin.os.tag.isDarwin()) return error.Unavailable;
    const fd = try lan.connectTimeout(.{ 127, 0, 0, 1 }, 11235, 3000);
    defer _ = std.c.close(fd);
    const one: c_int = 1;
    _ = std.c.setsockopt(fd, std.posix.SOL.SOCKET, std.posix.SO.NOSIGPIPE, &one, @sizeOf(c_int));
    const stall: std.posix.timeval = .{ .sec = 15, .usec = 0 };
    _ = std.c.setsockopt(fd, std.posix.SOL.SOCKET, std.posix.SO.SNDTIMEO, &stall, @sizeOf(std.posix.timeval));
    try writeAll(fd, head);
    try writeAll(fd, body);
    var buf: [max_head]u8 = undefined;
    var used: usize = 0;
    var remaining: ?usize = null;
    var deadline = monoMs() + 60_000;
    while (true) {
        var fds = [_]std.posix.pollfd{.{ .fd = fd, .events = std.posix.POLL.IN, .revents = 0 }};
        const ready = std.posix.poll(&fds, 1000) catch {
            if (remaining != null) return;
            return error.Unavailable;
        };
        if (ready == 0) {
            if (conn.peerClosed()) return;
            if (monoMs() < deadline) continue;
            if (remaining != null) return;
            return error.Unavailable;
        }
        const n = std.c.read(fd, buf[used..].ptr, buf.len - used);
        if (n <= 0) {
            if (remaining != null) return;
            return error.Unavailable;
        }
        deadline = monoMs() + 60_000;
        used += @intCast(n);
        if (remaining) |left| {
            const count = @min(used, left);
            remaining = left - count;
            conn.writeAll(buf[0..count]) catch return;
        } else {
            const end = if (std.mem.indexOf(u8, buf[0..used], "\r\n\r\n")) |at| at + 4 else {
                if (used == buf.len) return error.Unavailable;
                continue;
            };
            const response_head = buf[0..end];
            if (!std.mem.startsWith(u8, response_head, "HTTP/1.1 ")) return error.Unavailable;
            const size = (try uniqueHeader(response_head, "content-length")) orelse return error.Unavailable;
            const length = std.fmt.parseInt(usize, size, 10) catch return error.Unavailable;
            if ((try uniqueHeader(response_head, "transfer-encoding")) != null or used - end > length) return error.Unavailable;
            remaining = length - (used - end);
            conn.length_framed = true;
            // Native bridge alone decides its CORS response; don't re-add an origin it refused.
            conn.cors_len = 0;
            conn.writeAll(buf[0..used]) catch return;
        }
        if (remaining.? == 0) return;
        used = 0;
    }
}

test "App Bridge only relays native routes and never sends proxy or inference credentials" {
    const t = std.testing;
    const key = "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa";
    const headers = "GET /app/v1/chats HTTP/1.1\r\nHost: studio.example\r\n" ++
        "X-App-Bridge-Key: " ++ key ++ "\r\nOrigin: https://studio.example\r\n" ++
        "Authorization: Basic other\r\nCookie: session=private\r\nX-API-Key: inference\r\n\r\n";
    var buf: [max_head]u8 = undefined;
    const head = try buildHead(&buf, "GET", "/app/v1/chats", headers, 0);
    try t.expectEqualStrings("GET /app/v1/chats HTTP/1.1\r\nHost: 127.0.0.1:11235\r\nConnection: close\r\n" ++
        "Content-Type: application/json\r\nContent-Length: 0\r\nX-App-Bridge-Key: " ++ key ++ "\r\nOrigin: https://studio.example\r\n\r\n", head);
    try t.expectError(error.UnknownRoute, buildHead(&buf, "GET", "/app/v1/chats?key=x", headers, 0));
    try t.expectError(error.UnknownRoute, buildHead(&buf, "GET", "/app/v1/../v1/models", headers, 0));
    try t.expectError(error.UnknownRoute, buildHead(&buf, "GET", "/app/v1/chats/abc%2Fdef", headers, 0));
    try t.expectError(error.Unauthorized, buildHead(&buf, "GET", "/app/v1/chats", "GET /app/v1/chats HTTP/1.1\r\nAuthorization: Bearer " ++ key ++ "\r\n\r\n", 0));
    try t.expectError(error.InvalidRequest, buildHead(&buf, "GET", "/app/v1/chats", headers ++ "X-App-Bridge-Key: " ++ key ++ "\r\n", 0));
    try t.expectError(error.InvalidRequest, buildHead(&buf, "GET", "/app/v1/chats", headers ++ "Transfer-Encoding: chunked\r\n", 0));
    try t.expect(allowed("POST", "/app/v1/auth/login"));
    try t.expect(!allowed("GET", "/app/v1/auth/login"));
    try t.expect(allowed("POST", "/app/v1/auth/logout"));
    const login = "POST /app/v1/auth/login HTTP/1.1\r\nOrigin: https://studio.example\r\nContent-Type: application/json\r\nContent-Length: 2\r\n\r\n";
    _ = try buildHead(&buf, "POST", "/app/v1/auth/login", login, 2);
    try t.expectError(error.Unauthorized, buildHead(&buf, "POST", "/app/v1/auth/logout", login, 2));
    try t.expect(allowed("POST", "/app/v1/chats/01234567-89ab-cdef-0123-456789abcdef/turns"));
    try t.expect(allowed("POST", "/app/v1/chats/01234567-89ab-cdef-0123-456789abcdef/rename"));
    try t.expect(allowed("POST", "/app/v1/chats/01234567-89ab-cdef-0123-456789abcdef/delete"));
    try t.expect(!allowed("GET", "/app/v1/chats/01234567-89ab-cdef-0123-456789abcdef/delete"));
    try t.expect(allowed("GET", "/app/v1/models"));
    try t.expect(allowed("GET", "/app/v1/processes"));
    try t.expect(!allowed("POST", "/app/v1/processes"));
    try t.expect(allowed("POST", "/app/v1/models/select"));
    try t.expect(!allowed("POST", "/app/v1/models/other"));
    try t.expect(allowed("GET", "/app/v1/library/" ++ key));
    try t.expect(!allowed("POST", "/app/v1/library/" ++ key));
    try t.expect(allowed("POST", "/app/v1/library/" ++ key ++ "/trash"));
    try t.expect(!allowed("GET", "/app/v1/library/" ++ key ++ "/trash"));
    try t.expect(!allowed("POST", "/app/v1/library/not-a-file/trash"));
}

test "App Bridge relay preserves POST length and refuses malformed framing" {
    const t = std.testing;
    const key = "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa";
    const path = "/app/v1/chats/01234567-89ab-cdef-0123-456789abcdef/turns";
    const headers = "POST " ++ path ++ " HTTP/1.1\r\nContent-Type: application/json\r\nContent-Length: 2\r\nX-App-Bridge-Key: " ++ key ++ "\r\n\r\n";
    var buf: [max_head]u8 = undefined;
    const head = try buildHead(&buf, "POST", path, headers, 2);
    try t.expect(std.mem.indexOf(u8, head, "Content-Length: 2\r\n") != null);
    try t.expectError(error.InvalidRequest, buildHead(&buf, "POST", path, headers, 3));
    try t.expectEqual(max_turn_body, bodyLimit(path));
    try t.expectEqual(max_body, bodyLimit("/app/v1/chats"));
    try t.expectEqual(max_body, bodyLimit("/app/v1/chats/not-a-uuid/turns"));
    try t.expectError(error.TooLarge, buildHead(&buf, "POST", path, headers, max_turn_body + 1));
    try t.expectError(error.InvalidRequest, buildHead(&buf, "POST", path, headers ++ "Origin: https://foo.test\x01\r\n", 2));
}
