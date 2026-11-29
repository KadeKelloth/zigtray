# zigtray

Lightweight, zero-dependency Windows system tray library for Zig (0.17+).

## Features

- **Zero dependencies**: direct Win32 API bindings (`user32`, `shell32`, `gdi32`), no libc or external C wrappers required.
- **Icon support**: load `.ico` from memory (`@embedFile`), PE resources (`.rc` resource ID), disk path (with automatic executable-directory fallback for relative paths), raw `HICON`, or the default executable icon.
- **Context menus**: items with actions, toggle checks, separators, 32-bit PARGB icons, and native Windows 10/11 **dark mode**.
- **Modern protocol**: `NOTIFYICON_VERSION_4` with keyboard accessibility (`Enter`/`Space`) and accurate cursor coordinates.
- **Taskbar recovery**: automatically restores the tray icon if `explorer.exe` restarts (`TaskbarCreated`).
- **Callbacks**: click and double-click handlers.
- **Tooltips & notifications**: native hover tooltips and balloon notifications.
- **Event loops**: blocking (`tray.run()`) or poll-based (`tray.step()`) for games and custom message loops.
- **Unicode**: proper UTF-8 to UTF-16 conversion.

## Requirements

- Zig `0.17.0` or newer
- Target OS: Windows

## Installation

Add to your project:

```bash
zig fetch --save https://github.com/KadeKelloth/zigtray/archive/refs/tags/v0.1.3.tar.gz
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

fn onHello(t: *zigtray.Tray) void {
    t.showNotification("zigtray", "Notification from tray!");
}

fn onExit(t: *zigtray.Tray) void {
    t.stop();
}

pub fn main(init: std.process.Init) !void {
    const gpa = init.gpa;

    var tray = try zigtray.Tray.init(gpa, .{
        .tooltip = "My App",
        .icon = .default,
    });
    defer tray.deinit();

    var menu: zigtray.Menu = .empty;
    try menu.add(gpa, .{
        .id = 1,
        .text = "Show Notification",
        .action = onHello,
        .icon = .default,
    });
    try menu.addSeparator(gpa);
    try menu.add(gpa, .{
        .id = 2,
        .text = "Exit",
        .action = onExit,
    });

    tray.setMenu(menu);
    tray.run();
}
```

### Icon Sources

`zigtray.Icon` works for both the tray icon (`Options.icon`, `tray.setIcon`) and menu item icons (`MenuItem.icon`):

```zig
// 1. Embedded .ico bytes (single-file standalone binary, no runtime files needed)
.icon = .{ .bytes = @embedFile("assets/icon.ico") },

// 2. Embedded Win32 PE resource ID (from .rc file: `1 ICON "icon.ico"`)
.icon = .{ .resource = 1 },

// 3. File path on disk (relative paths fall back to the executable's directory)
.icon = .{ .path = "assets/icon.ico" },

// 4. Raw Win32 HICON handle
.icon = .{ .handle = my_hicon },

// 5. Default application icon
.icon = .default,
```

### Non-blocking Loop

If you run your own main loop (e.g. game engine or renderer):

```zig
while (tray.step()) {
    // your frame update / render logic
}
```

## License

MIT
