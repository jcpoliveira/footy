const app = @import("app.zig");

pub fn main() void {
    // AppKit must own the main thread; background work (speech) runs on dispatch queues.
    app.run();
}
