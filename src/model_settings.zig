//! Per-model settings: the current values of an engine's settings, persisted
//! as JSON in ~/Library/Application Support/Footy/settings/<engine id>.json:
//!
//!     { "version": 1, "values": { "voice": "af_heart", "speed": 1.1, … } }
//!
//! Choices are stored by option id and sliders as numbers; unknown keys and
//! invalid values fall back to the defaults. Main thread only.

const std = @import("std");
const objc = @import("objc.zig");
const engine_mod = @import("engine.zig");

const Id = objc.Id;
const send = objc.send;
const nsString = objc.nsString;
const Engine = engine_mod.Engine;
const Value = engine_mod.Value;
const Snapshot = engine_mod.Snapshot;

const file_version = 1;
const save_delay_ns: i64 = 400_000_000;

extern fn NSHomeDirectory() Id;
extern fn dispatch_time(when: u64, delta_ns: i64) u64;
extern fn dispatch_after_f(when: u64, queue: *anyopaque, context: ?*anyopaque, work: *const fn (?*anyopaque) callconv(.c) void) void;
extern var _dispatch_main_q: u8;

pub const Store = struct {
    engine: *const Engine,
    values: [engine_mod.max_settings]Value = undefined,
    save_scheduled: bool = false,

    /// Defaults overridden by the saved file, if any.
    pub fn init(engine: *const Engine) Store {
        std.debug.assert(engine.settings.len <= engine_mod.max_settings);
        var store: Store = .{ .engine = engine };
        for (engine.settings, 0..) |setting, i| store.values[i] = setting.default;
        store.load();
        store.normalize();
        return store;
    }

    pub fn snapshot(store: *const Store) Snapshot {
        return .{ .values = store.values };
    }

    pub fn get(store: *const Store, index: usize) Value {
        return store.values[index];
    }

    /// Sets a value, keeps dependent choices consistent and saves shortly after.
    pub fn set(store: *Store, index: usize, value: Value) void {
        store.values[index] = switch (store.engine.settings[index].control) {
            .slider => |slider| .{ .number = clampToStep(slider, value.number) },
            .choice => value,
        };
        store.normalize();
        store.scheduleSave();
    }

    /// The option id currently selected in the choice setting `index`.
    pub fn selectedId(store: *const Store, index: usize) [:0]const u8 {
        return store.engine.settings[index].control.choice.options[store.values[index].choice].id;
    }

    /// A filtered choice must hold an option of the group selected in its filter, when that group exists.
    fn normalize(store: *Store) void {
        for (store.engine.settings, 0..) |setting, i| {
            const choice = switch (setting.control) {
                .choice => |c| c,
                .slider => continue,
            };
            const filter_key = choice.filter_by orelse continue;
            const filter = store.engine.find(filter_key).?;
            const group = store.selectedId(filter);
            const first = engine_mod.firstInGroup(choice, group) orelse continue;
            const current = choice.options[store.values[i].choice].group orelse "";
            if (!std.mem.eql(u8, current, group)) store.values[i] = .{ .choice = first };
        }
    }

    fn path(store: *const Store) Id {
        const dir = send(Id, NSHomeDirectory(), "stringByAppendingPathComponent:", .{nsString("Library/Application Support/Footy/settings")});
        return send(Id, dir, "stringByAppendingPathComponent:", .{objc.concat(.{ nsString(store.engine.id), nsString(".json") })});
    }

    fn load(store: *Store) void {
        const data = send(?Id, objc.class("NSData"), "dataWithContentsOfFile:", .{store.path()}) orelse return;
        const root = send(?Id, objc.class("NSJSONSerialization"), "JSONObjectWithData:options:error:", .{
            data, @as(objc.NSUInteger, 0), @as(?*?Id, null),
        }) orelse return;
        if (!isKind(root, "NSDictionary")) return;
        const values = send(?Id, root, "objectForKey:", .{nsString("values")}) orelse return;
        if (!isKind(values, "NSDictionary")) return;

        for (store.engine.settings, 0..) |setting, i| {
            const saved = send(?Id, values, "objectForKey:", .{nsString(setting.key)}) orelse continue;
            switch (setting.control) {
                .choice => |choice| if (isKind(saved, "NSString")) {
                    const id = std.mem.span(send([*:0]const u8, saved, "UTF8String", .{}));
                    if (engine_mod.optionIndex(choice, id)) |option| store.values[i] = .{ .choice = option };
                },
                .slider => |slider| if (isKind(saved, "NSNumber")) {
                    store.values[i] = .{ .number = clampToStep(slider, send(f64, saved, "doubleValue", .{})) };
                },
            }
        }
    }

    fn scheduleSave(store: *Store) void {
        if (store.save_scheduled) return;
        store.save_scheduled = true;
        dispatch_after_f(dispatch_time(0, save_delay_ns), &_dispatch_main_q, store, &saveLater);
    }

    fn saveLater(context: ?*anyopaque) callconv(.c) void {
        const store: *Store = @ptrCast(@alignCast(context));
        store.save_scheduled = false;
        store.save();
    }

    fn save(store: *const Store) void {
        const pool = objc.objc_autoreleasePoolPush();
        defer objc.objc_autoreleasePoolPop(pool);

        const values = send(Id, objc.class("NSMutableDictionary"), "dictionary", .{});
        for (store.engine.settings, 0..) |setting, i| {
            const value = switch (store.values[i]) {
                // Via the shortest decimal text, so 0.2 is written as 0.2, not 0.20000000000000001.
                .number => |n| send(Id, objc.class("NSDecimalNumber"), "decimalNumberWithString:", .{objc.nsFormat("{d}", .{n})}),
                .choice => nsString(store.selectedId(i)),
            };
            send(void, values, "setObject:forKey:", .{ value, nsString(setting.key) });
        }
        const root = send(Id, objc.class("NSMutableDictionary"), "dictionary", .{});
        send(void, root, "setObject:forKey:", .{ send(Id, objc.class("NSNumber"), "numberWithInt:", .{@as(c_int, file_version)}), nsString("version") });
        send(void, root, "setObject:forKey:", .{ values, nsString("values") });

        const pretty_sorted: objc.NSUInteger = 1 | 2; // NSJSONWritingPrettyPrinted | NSJSONWritingSortedKeys
        const data = send(?Id, objc.class("NSJSONSerialization"), "dataWithJSONObject:options:error:", .{
            root, pretty_sorted, @as(?*?Id, null),
        }) orelse return;
        const file = store.path();
        _ = send(objc.BOOL, send(Id, objc.class("NSFileManager"), "defaultManager", .{}), "createDirectoryAtPath:withIntermediateDirectories:attributes:error:", .{
            send(Id, file, "stringByDeletingLastPathComponent", .{}), objc.YES, @as(?Id, null), @as(?*?Id, null),
        });
        _ = send(objc.BOOL, data, "writeToFile:atomically:", .{ file, objc.YES });
    }
};

fn isKind(object: Id, class_name: [*:0]const u8) bool {
    return send(objc.BOOL, object, "isKindOfClass:", .{objc.class(class_name)}) == objc.YES;
}

fn clampToStep(slider: engine_mod.Slider, value: f64) f64 {
    const stepped = slider.min + @round((value - slider.min) / slider.step) * slider.step;
    return std.math.clamp(stepped, slider.min, slider.max);
}
