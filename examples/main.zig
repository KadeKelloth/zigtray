const std = @import("std");
const zigtray = @import("zigtray");

const Mode = enum {
    normal,
    silent,
};

const App = struct {
    mode: Mode = .normal,
    notify_count: u32 = 0,
};

fn onHello(t: *zigtray.Tray) void {
    const app = t.userData(App) orelse return;
    app.notify_count += 1;
    if (app.mode == .normal) {
        t.showNotification("zigtray", "Notification from native Zig tray!");
    }
}

fn onModeNormal(t: *zigtray.Tray) void {
    const app = t.userData(App) orelse return;
    app.mode = .normal;
    t.setChecked(10, true);
    t.setChecked(11, false);
    t.setItemText(1, "Mode: Normal");
}

fn onModeSilent(t: *zigtray.Tray) void {
    const app = t.userData(App) orelse return;
    app.mode = .silent;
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
        .tooltip = "zigtray example",
        .icon = .default,
        .user_data = &app,
    });
    defer tray.deinit();

    var mode_menu: zigtray.Menu = .empty;
    try mode_menu.add(gpa, .{
        .id = 10,
        .text = "Normal",
        .checked = true,
        .action = onModeNormal,
    });
    try mode_menu.add(gpa, .{
        .id = 11,
        .text = "Silent",
        .action = onModeSilent,
    });

    var menu: zigtray.Menu = .empty;
    try menu.add(gpa, .{
        .id = 1,
        .text = "Mode: Normal",
        .enabled = false,
    });
    try menu.add(gpa, .{
        .id = 2,
        .text = "Send Notification",
        .action = onHello,
        .icon = .default,
    });
    try menu.addSubmenu(gpa, "Mode", mode_menu);
    try menu.addSeparator(gpa);
    try menu.add(gpa, .{
        .id = 3,
        .text = "Exit",
        .action = onExit,
    });

    tray.setMenu(menu);
    tray.showNotification("zigtray", "Application started in system tray.");
    tray.run();
}
