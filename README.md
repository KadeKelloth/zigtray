# zigtray

Lightweight, zero-dependency Windows system tray library for Zig (0.17+).

## Features

- **Zero dependencies**: direct Win32 API bindings (`user32`, `shell32`, `gdi32`, `kernel32`), no libc or external C wrappers required.
- **Icon support**: load `.ico` from memory (`@embedFile`), PE resources (`.rc` resource ID), disk path (with automatic executable-directory fallback for relative paths), raw `HICON`, or the default executable icon.
- **Context menus & submenus**: nested submenus, items with actions, toggle checks, enabled/disabled state, separators, 32-bit PARGB icons, live item update helpers, and native Windows 10/11 **dark mode**.
- **User data**: attach typed application state via `Options.user_data` / `tray.userData(T)` so callbacks do not require global variables.
- **Modern protocol**: `NOTIFYICON_VERSION_4` with keyboard accessibility (`Enter`/`Space`) and accurate cursor coordinates.
- **Taskbar recovery**: automatically restores the tray icon if `explorer.exe` restarts (`TaskbarCreated`).
- **Callbacks**: click and double-click handlers.
- **Tooltips & notifications**: native hover tooltips and balloon notifications.
- **Event loops**: blocking (`tray.run()`) or poll-based (`tray.step()`) for games and custom message loops.
- **Unicode**: proper UTF-8 to UTF-16 conversion.

## Requirements

- Zig `0.17.0` or newer (verified on `0.17.1`)
- Target OS: Windows

## Installation

Add to your project:

```bash
zig fetch --save https://github.com/KadeKelloth/zigtray/archive/refs/tags/v0.1.4.tar.gz
```

In your `build.zig`:

```zig
const zigtray = b.dependency("zigtray", .{
    .target = target,
    .optimize = optimize,
});
exe.root_module.addImport("zigtray", zigtray.module("zigtray"));
```

## Quick Start

```zig
const std = @import("std");
const zigtray = @import("zigtray");

const app_icon = @embedFile("assets/icon.ico");

const App = struct {
    silent: bool = false,
};

fn onHello(t: *zigtray.Tray) void {
    const app = t.userData(App) orelse return;
    if (!app.silent) {
        t.showNotification("zigtray", "Notification from tray!");
    }
}

fn onModeNormal(t: *zigtray.Tray) void {
    const app = t.userData(App) orelse return;
    app.silent = false;
    t.setChecked(10, true);
    t.setChecked(11, false);
    t.setItemText(1, "Mode: Normal");
}

fn onModeSilent(t: *zigtray.Tray) void {
    const app = t.userData(App) orelse return;
    app.silent = true;
    t.setChecked(10, false);
    t.setChecked(11, true);
    t.setItemText(1, "Mode: Silent");
}

fn onExit(t: *zigtray.Tray) void {
    t.stop();
}

pub fn main(init: std.process.Init) !void {
    const gpa = init.gpa;
    var app: App = .{};

    var tray = try zigtray.Tray.init(gpa, .{
        .tooltip = "My App",
        .icon = .{ .bytes = app_icon },
        .user_data = &app,
    });
    defer tray.deinit();

    var mode_menu: zigtray.Menu = .empty;
    try mode_menu.add(gpa, .{ .id = 10, .text = "Normal", .checked = true, .action = onModeNormal });
    try mode_menu.add(gpa, .{ .id = 11, .text = "Silent", .action = onModeSilent });

    var menu: zigtray.Menu = .empty;
    try menu.add(gpa, .{ .id = 1, .text = "Mode: Normal", .enabled = false });
    try menu.add(gpa, .{ .id = 2, .text = "Show Notification", .action = onHello, .icon = .{ .bytes = app_icon } });
    try menu.addSubmenu(gpa, "Mode", mode_menu);
    try menu.addSeparator(gpa);
    try menu.add(gpa, .{ .id = 3, .text = "Exit", .action = onExit });

    tray.setMenu(menu);
    tray.run();
}
```

## API Reference

### Top-Level Exports

`zigtray` exports:
- `Tray`, `Options`, `Menu`, `MenuItem`, `Icon`, `Error`
- `utf8ToWideZ(dst: []win32.WCHAR, src: []const u8) void`
- `win32`: direct Win32 types, constants, and `extern` bindings (`HICON`, `DestroyIcon`, `CreateIconFromResourceEx`, `NOTIFYICONDATAW`, etc.)

### `Options`

```zig
pub const Options = struct {
    tooltip: []const u8 = "zigtray",
    icon: Icon = .default,
    dark_mode: bool = true,
    user_data: ?*anyopaque = null,
    on_click: ?*const fn (tray: *Tray) void = null,
    on_double_click: ?*const fn (tray: *Tray) void = null,
};
```

### `Tray`

Public fields of note:
- `tray.user_data: ?*anyopaque` — arbitrary pointer passed via `Options.user_data` (or updated at runtime).
- `tray.menu: ?Menu` — current menu tree (owned and freed by `Tray`).
- `tray.on_click: ?*const fn (tray: *Tray) void`
- `tray.on_dbl_click: ?*const fn (tray: *Tray) void`
- `tray.hwnd: win32.HWND`, `tray.hicon: ?win32.HICON`, `tray.running: bool`

Methods:
- `Tray.init(alloc: std.mem.Allocator, opts: Options) Error!*Tray`
- `tray.deinit() void`
- `tray.userData(comptime T: type) ?*T` — typed cast of `tray.user_data`.
- `tray.setMenu(m: Menu) void` — transfers ownership of `m` (and all nested submenus) to `Tray` and caches menu item bitmaps.
- `tray.findItem(id: u16) ?*MenuItem` — recursively searches the menu and all submenus by item ID.
- `tray.setChecked(id: u16, checked: bool) void`
- `tray.setEnabled(id: u16, enabled: bool) void`
- `tray.setItemText(id: u16, text: []const u8) void` — updates item label without rebuilding the menu; the slice must remain valid while the menu is used.
- `tray.setItemIcon(id: u16, icon: ?Icon) void` — replaces or clears a menu item's cached icon bitmap.
- `tray.setTooltip(txt: []const u8) void`
- `tray.setIcon(ic: Icon) void`
- `tray.showNotification(title: []const u8, body: []const u8) void`
- `tray.setDarkMode(enable: bool) void`
- `tray.run() void` — blocking Win32 message loop.
- `tray.step() bool` — non-blocking poll step; returns `false` once stopped or `WM_QUIT` is received.
- `tray.stop() void`

### `Menu` & `MenuItem`

```zig
pub const MenuItem = struct {
    id: u16 = 0,
    text: []const u8 = "",
    action: ?*const fn (tray: *Tray) void = null,
    icon: ?Icon = null,
    enabled: bool = true,
    checked: bool = false,
    separator: bool = false,
    submenu: ?Menu = null,
    cached_bitmap: ?win32.HBITMAP = null,
};
```

`Menu` methods:
- `Menu.empty`
- `menu.deinit(gpa: std.mem.Allocator) void` (recursively frees submenus and cached bitmaps)
- `menu.add(gpa: std.mem.Allocator, it: MenuItem) !void`
- `menu.addSeparator(gpa: std.mem.Allocator) !void`
- `menu.addSubmenu(gpa: std.mem.Allocator, text: []const u8, sub: Menu) !void`
- `menu.findItem(id: u16) ?*MenuItem`
- `menu.setChecked(id: u16, checked: bool) void`
- `menu.setEnabled(id: u16, enabled: bool) void`
- `menu.setItemText(id: u16, text: []const u8) void`
- `menu.setItemIcon(id: u16, icon: ?Icon) void`

To give a submenu parent its own `id`, `icon`, or `enabled` state, pass it directly via `menu.add(gpa, .{ .id = ..., .text = "Refresh", .submenu = refresh_menu })`.

### Icon Sources & `HICON` Ownership

`zigtray.Icon` works for both the tray icon (`Options.icon`, `tray.setIcon`) and menu item icons (`MenuItem.icon`, `tray.setItemIcon`):

- Embedded `.ico` bytes (single-file standalone binary): `.icon = .{ .bytes = @embedFile("assets/icon.ico") }`
- Embedded Win32 PE resource ID (`.rc` file, e.g. `1 ICON "icon.ico"`): `.icon = .{ .resource = 1 }`
- File path on disk (relative paths fall back to the executable's directory): `.icon = .{ .path = "assets/icon.ico" }`
- Raw Win32 `HICON` handle: `.icon = .{ .handle = my_hicon }`
- Default application icon: `.icon = .default`

> **Important (`HICON` ownership):** For `.{ .handle = my_hicon }`, `zigtray` does **not** take ownership and never calls `DestroyIcon` on it. The caller is responsible for freeing manually created `HICON` handles (for example with `zigtray.win32.DestroyIcon`). When dynamically updating the tray icon (e.g. every second), call `tray.setIcon(.{ .handle = new_icon })` first and then destroy the previous `HICON` to avoid GDI/USER handle leaks and double-frees. Icons loaded from `.bytes`, `.path`, and `.resource` are owned and automatically destroyed by `zigtray`.

### Non-blocking Loop

If you run your own main loop (e.g. game engine or renderer):

```zig
while (tray.step()) {
    updateAndRender();
}
```

## License

MIT
