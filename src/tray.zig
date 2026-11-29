const std = @import("std");
const win32 = @import("win32.zig");

const WM_TRAY: win32.UINT = win32.WM_APP + 1;
const WND_CLASS = std.unicode.utf8ToUtf16LeStringLiteral("zigtray_wnd");
const TASKBAR_CREATED = std.unicode.utf8ToUtf16LeStringLiteral("TaskbarCreated");

pub const Icon = union(enum) {
    default,
    handle: win32.HICON,
    path: []const u8,
    bytes: []const u8,
    resource: u16,
};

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

pub const Menu = struct {
    items: std.ArrayList(MenuItem),

    pub const empty: Menu = .{ .items = .empty };

    pub fn deinit(self: *Menu, gpa: std.mem.Allocator) void {
        for (self.items.items) |*it| {
            if (it.cached_bitmap) |bm| _ = win32.DeleteObject(@ptrCast(bm));
            if (it.submenu) |*sub| sub.deinit(gpa);
        }
        self.items.deinit(gpa);
    }

    pub fn add(self: *Menu, gpa: std.mem.Allocator, it: MenuItem) !void {
        try self.items.append(gpa, it);
    }

    pub fn addSeparator(self: *Menu, gpa: std.mem.Allocator) !void {
        try self.items.append(gpa, .{ .id = 0, .separator = true });
    }

    pub fn addSubmenu(self: *Menu, gpa: std.mem.Allocator, text: []const u8, sub: Menu) !void {
        try self.items.append(gpa, .{
            .text = text,
            .submenu = sub,
        });
    }

    pub fn findItem(self: *Menu, id: u16) ?*MenuItem {
        for (self.items.items) |*it| {
            if (!it.separator and it.id == id and (id != 0 or it.submenu == null)) {
                return it;
            }
            if (it.submenu) |*sub| {
                if (sub.findItem(id)) |found| return found;
            }
        }
        return null;
    }

    pub fn setChecked(self: *Menu, id: u16, checked: bool) void {
        if (self.findItem(id)) |it| it.checked = checked;
    }

    pub fn setEnabled(self: *Menu, id: u16, enabled: bool) void {
        if (self.findItem(id)) |it| it.enabled = enabled;
    }

    pub fn setItemText(self: *Menu, id: u16, text: []const u8) void {
        if (self.findItem(id)) |it| it.text = text;
    }

    pub fn setItemIcon(self: *Menu, id: u16, icon: ?Icon) void {
        const it = self.findItem(id) orelse return;
        if (it.cached_bitmap) |bm| {
            _ = win32.DeleteObject(@ptrCast(bm));
            it.cached_bitmap = null;
        }
        it.icon = icon;
        if (icon) |ic| {
            it.cached_bitmap = makeMenuBitmap(ic);
        }
    }
};

pub const Options = struct {
    tooltip: []const u8 = "zigtray",
    icon: Icon = .default,
    dark_mode: bool = true,
    user_data: ?*anyopaque = null,
    on_click: ?*const fn (tray: *Tray) void = null,
    on_double_click: ?*const fn (tray: *Tray) void = null,
};

pub const Error = error{
    WindowCreationFailed,
    TrayRegistrationFailed,
    IconLoadFailed,
    OutOfMemory,
};

pub const Tray = struct {
    alloc: std.mem.Allocator,
    hwnd: win32.HWND,
    hinst: ?win32.HINSTANCE,
    hicon: ?win32.HICON,
    icon_owned: bool,
    menu: ?Menu,
    running: bool,
    wm_taskbar_created: win32.UINT,
    nid: win32.NOTIFYICONDATAW,
    user_data: ?*anyopaque,
    on_click: ?*const fn (tray: *Tray) void,
    on_dbl_click: ?*const fn (tray: *Tray) void,

    pub fn init(alloc: std.mem.Allocator, opts: Options) Error!*Tray {
        const hinst = win32.GetModuleHandleW(null);
        var wc: win32.WNDCLASSEXW = .{
            .lpfnWndProc = wndProc,
            .hInstance = hinst,
            .lpszClassName = WND_CLASS,
        };
        _ = win32.RegisterClassExW(&wc);

        const hwnd = win32.CreateWindowExW(
            0,
            WND_CLASS,
            null,
            win32.WS_OVERLAPPED,
            0, 0, 0, 0,
            null, null, hinst, null,
        ) orelse return Error.WindowCreationFailed;

        const self = alloc.create(Tray) catch {
            _ = win32.DestroyWindow(hwnd);
            return Error.OutOfMemory;
        };

        const loaded = loadIcon(opts.icon, 0, 0);
        const ico: ?win32.HICON = loaded.handle orelse win32.LoadIconW(null, win32.IDI_APPLICATION);
        const owned: bool = if (loaded.handle != null) loaded.owned else false;

        self.* = .{
            .alloc = alloc,
            .hwnd = hwnd,
            .hinst = hinst,
            .hicon = ico,
            .icon_owned = owned,
            .menu = null,
            .running = true,
            .wm_taskbar_created = win32.RegisterWindowMessageW(TASKBAR_CREATED),
            .nid = .{
                .cbSize = @sizeOf(win32.NOTIFYICONDATAW),
                .hWnd = hwnd,
                .uID = 1,
                .uFlags = win32.NIF_MESSAGE | win32.NIF_ICON | win32.NIF_TIP | win32.NIF_SHOWTIP,
                .uCallbackMessage = WM_TRAY,
                .hIcon = ico,
                .uTimeoutOrVersion = win32.NOTIFYICON_VERSION_4,
            },
            .user_data = opts.user_data,
            .on_click = opts.on_click,
            .on_dbl_click = opts.on_double_click,
        };

        utf8ToWideZ(&self.nid.szTip, opts.tooltip);
        _ = win32.SetWindowLongPtrW(hwnd, win32.GWLP_USERDATA, @intCast(@intFromPtr(self)));

        if (opts.dark_mode) {
            self.setDarkMode(true);
        }

        var ok = false;
        var retries: u32 = 0;
        while (retries < 6) : (retries += 1) {
            if (win32.Shell_NotifyIconW(win32.NIM_ADD, &self.nid) == win32.TRUE) {
                ok = true;
                break;
            }
            win32.Sleep(100);
        }

        if (!ok) {
            _ = win32.DestroyWindow(hwnd);
            if (owned and ico != null) _ = win32.DestroyIcon(ico.?);
            alloc.destroy(self);
            return Error.TrayRegistrationFailed;
        }

        self.nid.uTimeoutOrVersion = win32.NOTIFYICON_VERSION_4;
        _ = win32.Shell_NotifyIconW(win32.NIM_SETVERSION, &self.nid);

        return self;
    }

    pub fn deinit(self: *Tray) void {
        _ = win32.Shell_NotifyIconW(win32.NIM_DELETE, &self.nid);
        _ = win32.DestroyWindow(self.hwnd);
        if (self.icon_owned and self.hicon != null) _ = win32.DestroyIcon(self.hicon.?);
        if (self.menu) |*m| m.deinit(self.alloc);
        self.alloc.destroy(self);
    }

    pub fn userData(self: *const Tray, comptime T: type) ?*T {
        const ptr = self.user_data orelse return null;
        return @ptrCast(@alignCast(ptr));
    }

    pub fn setMenu(self: *Tray, m: Menu) void {
        var menu = m;
        cacheMenuBitmaps(&menu);
        if (self.menu) |*cur| cur.deinit(self.alloc);
        self.menu = menu;
    }

    pub fn findItem(self: *Tray, id: u16) ?*MenuItem {
        if (self.menu) |*m| return m.findItem(id);
        return null;
    }

    pub fn setChecked(self: *Tray, id: u16, checked: bool) void {
        if (self.menu) |*m| m.setChecked(id, checked);
    }

    pub fn setEnabled(self: *Tray, id: u16, enabled: bool) void {
        if (self.menu) |*m| m.setEnabled(id, enabled);
    }

    pub fn setItemText(self: *Tray, id: u16, text: []const u8) void {
        if (self.menu) |*m| m.setItemText(id, text);
    }

    pub fn setItemIcon(self: *Tray, id: u16, icon: ?Icon) void {
        if (self.menu) |*m| m.setItemIcon(id, icon);
    }

    pub fn setTooltip(self: *Tray, txt: []const u8) void {
        utf8ToWideZ(&self.nid.szTip, txt);
        self.nid.uFlags = win32.NIF_TIP | win32.NIF_SHOWTIP;
        _ = win32.Shell_NotifyIconW(win32.NIM_MODIFY, &self.nid);
        self.nid.uFlags = win32.NIF_MESSAGE | win32.NIF_ICON | win32.NIF_TIP | win32.NIF_SHOWTIP;
    }

    pub fn setIcon(self: *Tray, ic: Icon) void {
        const loaded = loadIcon(ic, 0, 0);
        const new_ico = loaded.handle orelse return;

        if (self.icon_owned and self.hicon != null) {
            _ = win32.DestroyIcon(self.hicon.?);
        }

        self.hicon = new_ico;
        self.icon_owned = loaded.owned;

        self.nid.hIcon = self.hicon;
        self.nid.uFlags = win32.NIF_ICON;
        _ = win32.Shell_NotifyIconW(win32.NIM_MODIFY, &self.nid);
        self.nid.uFlags = win32.NIF_MESSAGE | win32.NIF_ICON | win32.NIF_TIP | win32.NIF_SHOWTIP;
    }

    pub fn showNotification(self: *Tray, title: []const u8, body: []const u8) void {
        utf8ToWideZ(&self.nid.szInfoTitle, title);
        utf8ToWideZ(&self.nid.szInfo, body);
        self.nid.uFlags = win32.NIF_INFO;
        self.nid.dwInfoFlags = win32.NIIF_INFO;
        _ = win32.Shell_NotifyIconW(win32.NIM_MODIFY, &self.nid);
        self.nid.uFlags = win32.NIF_MESSAGE | win32.NIF_ICON | win32.NIF_TIP | win32.NIF_SHOWTIP;
    }

    pub fn step(self: *Tray) bool {
        var msg: win32.MSG = undefined;
        while (win32.PeekMessageW(&msg, null, 0, 0, win32.PM_REMOVE) != 0) {
            if (msg.message == win32.WM_QUIT) {
                self.running = false;
                return false;
            }
            _ = win32.TranslateMessage(&msg);
            _ = win32.DispatchMessageW(&msg);
        }
        return self.running;
    }

    pub fn run(self: *Tray) void {
        self.running = true;
        var msg: win32.MSG = undefined;
        while (self.running and win32.GetMessageW(&msg, null, 0, 0) > 0) {
            _ = win32.TranslateMessage(&msg);
            _ = win32.DispatchMessageW(&msg);
        }
        self.running = false;
    }

    pub fn stop(self: *Tray) void {
        self.running = false;
        win32.PostQuitMessage(0);
    }

    pub fn setDarkMode(self: *Tray, enable: bool) void {
        const uxtheme_dll = std.unicode.utf8ToUtf16LeStringLiteral("uxtheme.dll");
        const h = win32.LoadLibraryW(uxtheme_dll) orelse return;

        if (win32.GetProcAddress(h, @as([*:0]const u8, @ptrFromInt(135)))) |proc| {
            const set_app_mode: *const fn (mode: i32) callconv(.winapi) i32 = @ptrCast(proc);
            _ = set_app_mode(if (enable) 1 else 0);
        }
        if (win32.GetProcAddress(h, @as([*:0]const u8, @ptrFromInt(133)))) |proc| {
            const allow_wnd: *const fn (wnd: win32.HWND, allow: win32.BOOL) callconv(.winapi) win32.BOOL = @ptrCast(proc);
            _ = allow_wnd(self.hwnd, if (enable) win32.TRUE else win32.FALSE);
        }
        if (win32.GetProcAddress(h, @as([*:0]const u8, @ptrFromInt(136)))) |proc| {
            const flush_menus: *const fn () callconv(.winapi) void = @ptrCast(proc);
            flush_menus();
        }
    }

    fn popupMenu(self: *Tray, x: i32, y: i32) void {
        const m = if (self.menu) |*menu| menu else return;
        if (m.items.items.len == 0) return;

        var pt: win32.POINT = .{ .x = x, .y = y };
        if (x == 0 and y == 0) {
            _ = win32.GetCursorPos(&pt);
        }
        _ = win32.SetForegroundWindow(self.hwnd);

        const hmenu = win32.CreatePopupMenu() orelse return;
        defer _ = win32.DestroyMenu(hmenu);

        populateMenu(hmenu, m);

        const cmd = win32.TrackPopupMenu(hmenu, win32.TPM_RIGHTBUTTON | win32.TPM_RETURNCMD, pt.x, pt.y, 0, self.hwnd, null);
        _ = win32.PostMessageW(self.hwnd, win32.WM_NULL, 0, 0);

        if (cmd > 0) {
            const picked_id: u16 = @truncate(@as(u32, @bitCast(cmd)));
            if (self.findItem(picked_id)) |it| {
                if (it.action) |act| act(self);
            }
        }
    }
};

fn cacheMenuBitmaps(m: *Menu) void {
    for (m.items.items) |*it| {
        if (it.icon) |ic| {
            if (it.cached_bitmap == null) {
                it.cached_bitmap = makeMenuBitmap(ic);
            }
        }
        if (it.submenu) |*sub| {
            cacheMenuBitmaps(sub);
        }
    }
}

fn populateMenu(hmenu: win32.HMENU, m: *const Menu) void {
    var label_w: [256]win32.WCHAR = undefined;
    for (m.items.items, 0..) |*it, idx| {
        if (it.separator) {
            var mii: win32.MENUITEMINFOW = .{
                .fMask = win32.MIIM_FTYPE,
                .fType = win32.MFT_SEPARATOR,
            };
            _ = win32.InsertMenuItemW(hmenu, @intCast(idx), win32.TRUE, &mii);
            continue;
        }

        utf8ToWideZ(&label_w, it.text);

        var mask: win32.UINT = win32.MIIM_STRING | win32.MIIM_STATE;
        var state: win32.UINT = if (it.enabled) win32.MFS_ENABLED else win32.MFS_DISABLED;
        if (it.checked) state |= win32.MFS_CHECKED;

        var hsub: ?win32.HMENU = null;
        if (it.submenu) |*sub| {
            hsub = win32.CreatePopupMenu();
            if (hsub) |sh| {
                populateMenu(sh, sub);
                mask |= win32.MIIM_SUBMENU;
            }
        }
        if (it.submenu == null or it.id != 0) {
            mask |= win32.MIIM_ID;
        }
        if (it.cached_bitmap != null) {
            mask |= win32.MIIM_BITMAP;
        }

        var mii: win32.MENUITEMINFOW = .{
            .fMask = mask,
            .fState = state,
            .wID = it.id,
            .hSubMenu = hsub,
            .dwTypeData = &label_w,
            .hbmpItem = it.cached_bitmap,
        };
        if (win32.InsertMenuItemW(hmenu, @intCast(idx), win32.TRUE, &mii) == win32.FALSE) {
            if (hsub) |sh| _ = win32.DestroyMenu(sh);
        }
    }
}

const LoadedIcon = struct {
    handle: ?win32.HICON,
    owned: bool,
};

fn loadIcon(ic: Icon, cx: i32, cy: i32) LoadedIcon {
    const default_size_flag: win32.UINT = if (cx == 0 and cy == 0) win32.LR_DEFAULTSIZE else 0;

    return switch (ic) {
        .default => .{
            .handle = win32.LoadIconW(null, win32.IDI_APPLICATION),
            .owned = false,
        },
        .handle => |h| .{
            .handle = h,
            .owned = false,
        },
        .path => |p| blk: {
            const raw = loadIconFromPath(p, cx, cy, default_size_flag) orelse break :blk .{
                .handle = null,
                .owned = false,
            };
            break :blk .{
                .handle = raw,
                .owned = true,
            };
        },
        .bytes => |b| blk: {
            const raw = loadIconFromBytes(b, cx, cy) orelse break :blk .{
                .handle = null,
                .owned = false,
            };
            break :blk .{
                .handle = raw,
                .owned = true,
            };
        },
        .resource => |id| blk: {
            const hinst = win32.GetModuleHandleW(null);
            const raw = win32.LoadImageW(
                hinst,
                @ptrFromInt(id),
                win32.IMAGE_ICON,
                cx,
                cy,
                win32.LR_DEFAULTCOLOR | default_size_flag,
            ) orelse break :blk .{
                .handle = null,
                .owned = false,
            };
            break :blk .{
                .handle = @ptrCast(raw),
                .owned = true,
            };
        },
    };
}

pub fn isRelativePath(p: []const u8) bool {
    if (p.len == 0) return false;
    if (p[0] == '\\' or p[0] == '/') return false;
    if (p.len >= 2 and p[1] == ':') return false;
    return true;
}

pub fn resolveExeRelativePathW(dst: []win32.WCHAR, rel_path: []const u8) ?usize {
    if (dst.len < 2 or !isRelativePath(rel_path)) return null;

    var exe_buf: [1024]win32.WCHAR = undefined;
    const exe_len = win32.GetModuleFileNameW(null, &exe_buf, exe_buf.len);
    if (exe_len == 0 or exe_len >= exe_buf.len) return null;

    var dir_len: usize = 0;
    var i: usize = exe_len;
    while (i > 0) {
        i -= 1;
        if (exe_buf[i] == '\\' or exe_buf[i] == '/') {
            dir_len = i + 1;
            break;
        }
    }
    if (dir_len == 0 or dir_len >= dst.len) return null;

    @memcpy(dst[0..dir_len], exe_buf[0..dir_len]);

    const rel_dst = dst[dir_len..];
    utf8ToWideZ(rel_dst, rel_path);

    var rel_len: usize = 0;
    while (rel_len < rel_dst.len and rel_dst[rel_len] != 0) : (rel_len += 1) {
        if (rel_dst[rel_len] == '/') rel_dst[rel_len] = '\\';
    }
    if (rel_len == 0) return null;

    return dir_len + rel_len;
}

fn loadIconFromPath(p: []const u8, cx: i32, cy: i32, extra_flags: win32.UINT) ?win32.HICON {
    var p_w: [1024]win32.WCHAR = undefined;
    utf8ToWideZ(&p_w, p);
    const flags = win32.LR_LOADFROMFILE | extra_flags;

    if (win32.LoadImageW(null, &p_w, win32.IMAGE_ICON, cx, cy, flags)) |raw| {
        return @ptrCast(raw);
    }

    if (isRelativePath(p)) {
        var exe_rel: [1024]win32.WCHAR = undefined;
        if (resolveExeRelativePathW(&exe_rel, p) != null) {
            if (win32.LoadImageW(null, &exe_rel, win32.IMAGE_ICON, cx, cy, flags)) |raw| {
                return @ptrCast(raw);
            }
        }
    }

    return null;
}

pub fn selectIcoEntry(data: []const u8, target_w: i32, target_h: i32) ?[]const u8 {
    if (data.len < 6) return null;

    const reserved = std.mem.readInt(u16, data[0..2], .little);
    const img_type = std.mem.readInt(u16, data[2..4], .little);
    const count = std.mem.readInt(u16, data[4..6], .little);

    if (reserved != 0 or img_type != 1 or count == 0) return null;

    const dir_end: usize = 6 + @as(usize, count) * 16;
    if (data.len < dir_end) return null;

    var best_slice: ?[]const u8 = null;
    var best_fits = false;
    var best_diff: u32 = std.math.maxInt(u32);
    var best_bpp: u16 = 0;

    for (0..count) |idx| {
        const off = 6 + idx * 16;
        const raw_w = data[off];
        const raw_h = data[off + 1];
        const bpp = std.mem.readInt(u16, data[off + 6 ..][0..2], .little);
        const bytes_in_res = std.mem.readInt(u32, data[off + 8 ..][0..4], .little);
        const image_offset = std.mem.readInt(u32, data[off + 12 ..][0..4], .little);

        if (bytes_in_res == 0) continue;
        const start: u64 = image_offset;
        const end: u64 = start + bytes_in_res;
        if (end > data.len) continue;

        const w: i32 = if (raw_w == 0) 256 else raw_w;
        const h: i32 = if (raw_h == 0) 256 else raw_h;
        const fits = (w >= target_w and h >= target_h);
        const diff: u32 = @abs(w - target_w) + @abs(h - target_h);

        const is_better = if (best_slice == null)
            true
        else if (fits != best_fits)
            fits
        else if (diff != best_diff)
            diff < best_diff
        else
            bpp > best_bpp;

        if (is_better) {
            best_slice = data[@intCast(start)..@intCast(end)];
            best_fits = fits;
            best_diff = diff;
            best_bpp = bpp;
        }
    }

    return best_slice;
}

pub fn loadIconFromBytes(data: []const u8, cx: i32, cy: i32) ?win32.HICON {
    const target_w: i32 = if (cx > 0) cx else win32.GetSystemMetrics(win32.SM_CXICON);
    const target_h: i32 = if (cy > 0) cy else win32.GetSystemMetrics(win32.SM_CYICON);

    const entry = selectIcoEntry(data, target_w, target_h) orelse return null;
    const flags: win32.UINT = win32.LR_DEFAULTCOLOR | (if (cx == 0 and cy == 0) win32.LR_DEFAULTSIZE else 0);

    return win32.CreateIconFromResourceEx(
        entry.ptr,
        @intCast(entry.len),
        win32.TRUE,
        0x00030000,
        cx,
        cy,
        flags,
    );
}

fn makeMenuBitmap(ic: Icon) ?win32.HBITMAP {
    const cx = win32.GetSystemMetrics(win32.SM_CXSMICON);
    const cy = win32.GetSystemMetrics(win32.SM_CYSMICON);

    const loaded = loadIcon(ic, cx, cy);
    const hico = loaded.handle orelse return null;
    defer if (loaded.owned) {
        _ = win32.DestroyIcon(hico);
    };

    const hdc_scr = win32.GetDC(null) orelse return null;
    defer _ = win32.ReleaseDC(null, hdc_scr);

    const hdc_mem = win32.CreateCompatibleDC(hdc_scr) orelse return null;
    defer _ = win32.DeleteDC(hdc_mem);

    var bmi: win32.BITMAPINFO = .{
        .bmiHeader = .{ .biWidth = cx, .biHeight = cy },
    };

    var bits: ?*anyopaque = null;
    const hbm = win32.CreateDIBSection(hdc_scr, &bmi, win32.DIB_RGB_COLORS, &bits, null, 0) orelse return null;

    const old_obj = win32.SelectObject(hdc_mem, @ptrCast(hbm));
    defer _ = win32.SelectObject(hdc_mem, old_obj);

    _ = win32.DrawIconEx(hdc_mem, 0, 0, hico, cx, cy, 0, null, win32.DI_NORMAL);

    if (bits) |raw| {
        const total: usize = @intCast(cx * cy);
        const px: [*][4]u8 = @ptrCast(@alignCast(raw));
        var has_alpha = false;
        for (0..total) |i| {
            if (px[i][3] != 0) {
                has_alpha = true;
                break;
            }
        }
        if (!has_alpha) {
            for (0..total) |i| {
                if (px[i][0] != 0 or px[i][1] != 0 or px[i][2] != 0) px[i][3] = 255;
            }
        }
    }

    return hbm;
}

fn wndProc(hwnd: ?win32.HWND, msg: win32.UINT, wp: win32.WPARAM, lp: win32.LPARAM) callconv(.winapi) win32.LRESULT {
    const raw = win32.GetWindowLongPtrW(hwnd, win32.GWLP_USERDATA);
    if (raw == 0) return win32.DefWindowProcW(hwnd, msg, wp, lp);

    const self: *Tray = @ptrFromInt(@as(usize, @intCast(raw)));

    if (msg == self.wm_taskbar_created and self.wm_taskbar_created != 0) {
        if (win32.Shell_NotifyIconW(win32.NIM_ADD, &self.nid) == win32.TRUE) {
            self.nid.uTimeoutOrVersion = win32.NOTIFYICON_VERSION_4;
            _ = win32.Shell_NotifyIconW(win32.NIM_SETVERSION, &self.nid);
        }
        return 0;
    }

    switch (msg) {
        WM_TRAY => {
            const ev: u16 = @truncate(@as(usize, @bitCast(lp)));
            const pt_x: i32 = @as(i16, @truncate(@as(isize, @bitCast(wp))));
            const pt_y: i32 = @as(i16, @truncate(@as(isize, @bitCast(wp >> 16))));
            switch (ev) {
                win32.NIN_SELECT, win32.NIN_KEYSELECT, win32.WM_LBUTTONUP => if (self.on_click) |cb| cb(self),
                win32.WM_LBUTTONDBLCLK => if (self.on_dbl_click) |cb| cb(self),
                win32.WM_CONTEXTMENU, win32.WM_RBUTTONUP => self.popupMenu(pt_x, pt_y),
                else => {},
            }
            return 0;
        },
        win32.WM_DESTROY => {
            win32.PostQuitMessage(0);
            return 0;
        },
        else => return win32.DefWindowProcW(hwnd, msg, wp, lp),
    }
}

pub fn utf8ToWideZ(dst: []win32.WCHAR, src: []const u8) void {
    if (dst.len == 0) return;
    const max_len = dst.len - 1;
    var written: usize = 0;
    var v = std.unicode.Utf8View.init(src) catch {
        dst[0] = 0;
        return;
    };
    var it = v.iterator();
    while (it.nextCodepointSlice()) |slice| {
        var tmp: [2]u16 = undefined;
        const n = std.unicode.utf8ToUtf16Le(&tmp, slice) catch break;
        if (written + n > max_len) break;
        @memcpy(dst[written .. written + n], tmp[0..n]);
        written += n;
    }
    dst[written] = 0;
}
