const std = @import("std");
pub const win32 = @import("win32.zig");
const tray = @import("tray.zig");

pub const Tray = tray.Tray;
pub const Menu = tray.Menu;
pub const MenuItem = tray.MenuItem;
pub const Icon = tray.Icon;
pub const Options = tray.Options;
pub const Error = tray.Error;
pub const utf8ToWideZ = tray.utf8ToWideZ;

test "utf8ToWideZ ascii and unicode" {
    var buf: [32]win32.WCHAR = undefined;
    utf8ToWideZ(&buf, "Hello");
    try std.testing.expectEqual(@as(win32.WCHAR, 'H'), buf[0]);
    try std.testing.expectEqual(@as(win32.WCHAR, 'e'), buf[1]);
    try std.testing.expectEqual(@as(win32.WCHAR, 'l'), buf[2]);
    try std.testing.expectEqual(@as(win32.WCHAR, 'l'), buf[3]);
    try std.testing.expectEqual(@as(win32.WCHAR, 'o'), buf[4]);
    try std.testing.expectEqual(@as(win32.WCHAR, 0), buf[5]);

    utf8ToWideZ(&buf, "Трей");
    try std.testing.expectEqual(@as(win32.WCHAR, 0x0422), buf[0]);
    try std.testing.expectEqual(@as(win32.WCHAR, 0x0440), buf[1]);
    try std.testing.expectEqual(@as(win32.WCHAR, 0x0435), buf[2]);
    try std.testing.expectEqual(@as(win32.WCHAR, 0x0439), buf[3]);
    try std.testing.expectEqual(@as(win32.WCHAR, 0), buf[4]);
}

test "menu item construction" {
    const allocator = std.testing.allocator;
    var menu: Menu = .empty;
    defer menu.deinit(allocator);

    try menu.add(allocator, .{
        .id = 1,
        .text = "Item 1",
    });
    try menu.addSeparator(allocator);
    try menu.add(allocator, .{
        .id = 2,
        .text = "Item 2",
    });

    try std.testing.expectEqual(@as(usize, 3), menu.items.items.len);
    try std.testing.expectEqual(@as(u16, 1), menu.items.items[0].id);
    try std.testing.expect(menu.items.items[1].separator);
    try std.testing.expectEqual(@as(u16, 2), menu.items.items[2].id);
}

fn writeIcoEntry(buf: []u8, w: u8, h: u8, bpp: u16, size: u32, offset: u32) void {
    @memset(buf[0..16], 0);
    buf[0] = w;
    buf[1] = h;
    std.mem.writeInt(u16, buf[4..6], 1, .little);
    std.mem.writeInt(u16, buf[6..8], bpp, .little);
    std.mem.writeInt(u32, buf[8..12], size, .little);
    std.mem.writeInt(u32, buf[12..16], offset, .little);
}

test "selectIcoEntry picks best matching size and bpp" {
    var buf: [70 + 16]u8 = @splat(0);
    std.mem.writeInt(u16, buf[0..2], 0, .little);
    std.mem.writeInt(u16, buf[2..4], 1, .little);
    std.mem.writeInt(u16, buf[4..6], 4, .little);

    writeIcoEntry(buf[6..22], 16, 16, 8, 4, 70);
    writeIcoEntry(buf[22..38], 16, 16, 32, 4, 74);
    writeIcoEntry(buf[38..54], 32, 32, 32, 4, 78);
    writeIcoEntry(buf[54..70], 0, 0, 32, 4, 82);

    @memcpy(buf[70..74], "16_8");
    @memcpy(buf[74..78], "1632");
    @memcpy(buf[78..82], "3232");
    @memcpy(buf[82..86], "256_");

    try std.testing.expectEqualStrings("1632", tray.selectIcoEntry(&buf, 16, 16).?);
    try std.testing.expectEqualStrings("3232", tray.selectIcoEntry(&buf, 24, 24).?);
    try std.testing.expectEqualStrings("3232", tray.selectIcoEntry(&buf, 32, 32).?);
    try std.testing.expectEqualStrings("256_", tray.selectIcoEntry(&buf, 64, 64).?);
    try std.testing.expectEqualStrings("256_", tray.selectIcoEntry(&buf, 512, 512).?);
}

test "selectIcoEntry rejects malformed data" {
    try std.testing.expect(tray.selectIcoEntry(&.{}, 16, 16) == null);
    try std.testing.expect(tray.selectIcoEntry(&.{ 0, 0, 1, 0 }, 16, 16) == null);
    try std.testing.expect(tray.selectIcoEntry(&.{ 0, 0, 2, 0, 1, 0 }, 16, 16) == null);
    try std.testing.expect(tray.selectIcoEntry(&.{ 0, 0, 1, 0, 0, 0 }, 16, 16) == null);
    var bad: [22]u8 = @splat(0);
    std.mem.writeInt(u16, bad[2..4], 1, .little);
    std.mem.writeInt(u16, bad[4..6], 1, .little);
    writeIcoEntry(bad[6..22], 16, 16, 32, 100, 22);
    try std.testing.expect(tray.selectIcoEntry(&bad, 16, 16) == null);
}

test "loadIconFromBytes creates valid HICON from in-memory .ico" {
    const dib_size: u32 = 40 + 16 * 16 * 4 + 16 * 4;
    var ico: [6 + 16 + dib_size]u8 = @splat(0);

    std.mem.writeInt(u16, ico[0..2], 0, .little);
    std.mem.writeInt(u16, ico[2..4], 1, .little);
    std.mem.writeInt(u16, ico[4..6], 1, .little);

    writeIcoEntry(ico[6..22], 16, 16, 32, dib_size, 22);

    std.mem.writeInt(u32, ico[22..26], 40, .little);
    std.mem.writeInt(i32, ico[26..30], 16, .little);
    std.mem.writeInt(i32, ico[30..34], 32, .little);
    std.mem.writeInt(u16, ico[34..36], 1, .little);
    std.mem.writeInt(u16, ico[36..38], 32, .little);

    const hicon = tray.loadIconFromBytes(&ico, 16, 16);
    try std.testing.expect(hicon != null);
    defer _ = win32.DestroyIcon(hicon);

    try std.testing.expect(tray.loadIconFromBytes("not an ico", 16, 16) == null);
}

test "isRelativePath and resolveExeRelativePathW" {
    try std.testing.expect(tray.isRelativePath("icon.ico"));
    try std.testing.expect(tray.isRelativePath("assets/icon.ico"));
    try std.testing.expect(!tray.isRelativePath(""));
    try std.testing.expect(!tray.isRelativePath("C:\\assets\\icon.ico"));
    try std.testing.expect(!tray.isRelativePath("D:/icon.ico"));
    try std.testing.expect(!tray.isRelativePath("\\\\server\\share\\icon.ico"));
    try std.testing.expect(!tray.isRelativePath("/absolute/icon.ico"));

    var buf: [1024]win32.WCHAR = undefined;
    const len = tray.resolveExeRelativePathW(&buf, "assets/test.ico") orelse unreachable;
    try std.testing.expect(len > 15);
    try std.testing.expectEqual(@as(win32.WCHAR, 0), buf[len]);

    const expected_suffix = std.unicode.utf8ToUtf16LeStringLiteral("\\assets\\test.ico");
    try std.testing.expectEqualSlices(win32.WCHAR, expected_suffix, buf[len - expected_suffix.len .. len]);
}

test "submenu and menu update helpers" {
    const allocator = std.testing.allocator;
    var menu: Menu = .empty;
    defer menu.deinit(allocator);

    var mode_sub: Menu = .empty;
    try mode_sub.add(allocator, .{ .id = 10, .text = "Normal", .checked = true });
    try mode_sub.add(allocator, .{ .id = 11, .text = "Silent" });

    var nested_sub: Menu = .empty;
    try nested_sub.add(allocator, .{ .id = 20, .text = "1s", .checked = true });
    try nested_sub.add(allocator, .{ .id = 21, .text = "5s" });
    try mode_sub.addSubmenu(allocator, "Refresh", nested_sub);

    try menu.add(allocator, .{ .id = 1, .text = "Status: Idle", .enabled = false });
    try menu.addSeparator(allocator);
    try menu.addSubmenu(allocator, "Mode", mode_sub);

    try std.testing.expect(menu.findItem(0) == null);
    try std.testing.expect(menu.findItem(999) == null);

    menu.setItemText(1, "Status: Running");
    menu.setEnabled(1, true);
    const status = menu.findItem(1).?;
    try std.testing.expectEqualStrings("Status: Running", status.text);
    try std.testing.expect(status.enabled);

    menu.setChecked(10, false);
    menu.setChecked(11, true);
    try std.testing.expect(!menu.findItem(10).?.checked);
    try std.testing.expect(menu.findItem(11).?.checked);

    menu.setChecked(20, false);
    menu.setChecked(21, true);
    menu.setItemText(21, "5s (active)");
    const rate = menu.findItem(21).?;
    try std.testing.expect(rate.checked);
    try std.testing.expectEqualStrings("5s (active)", rate.text);

    menu.setItemIcon(1, .default);
    try std.testing.expect(menu.findItem(1).?.cached_bitmap != null);
    menu.setItemIcon(1, null);
    try std.testing.expect(menu.findItem(1).?.cached_bitmap == null);
}

test "userData typed accessor" {
    const App = struct {
        count: u32,
    };
    var app: App = .{ .count = 42 };
    var t: Tray = undefined;
    t.user_data = null;
    try std.testing.expect(t.userData(App) == null);

    t.user_data = &app;
    const got = t.userData(App).?;
    try std.testing.expectEqual(@as(u32, 42), got.count);
    got.count = 99;
    try std.testing.expectEqual(@as(u32, 99), app.count);
}
