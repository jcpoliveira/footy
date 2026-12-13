const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});
    // Release builds pass the git tag (without the leading "v"); see .github/workflows/release.yml.
    const version = b.option([]const u8, "version", "App version written to Info.plist") orelse "0.0.0-dev";

    // Prebuilt sherpa-onnx C API (Kokoro TTS runtime); downloaded once and cached by Zig.
    const fetch_sherpa = b.addSystemCommand(&.{"sh"});
    fetch_sherpa.addFileArg(b.path("tools/fetch-sherpa-onnx.sh"));
    fetch_sherpa.addArg(@tagName(target.result.cpu.arch));
    const sherpa_dir = fetch_sherpa.addOutputDirectoryArg("sherpa-onnx");
    const sherpa_c = b.addTranslateC(.{
        .root_source_file = sherpa_dir.path(b, "include/c-api.h"),
        .target = target,
        .optimize = optimize,
    });

    const exe = b.addExecutable(.{
        .name = "footy",
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/main.zig"),
            .target = target,
            .optimize = optimize,
            .link_libc = true,
        }),
    });
    exe.root_module.linkFramework("AppKit", .{});
    exe.root_module.linkFramework("Carbon", .{});
    exe.root_module.linkFramework("AudioToolbox", .{});
    exe.root_module.linkFramework("ApplicationServices", .{});
    exe.root_module.linkFramework("NaturalLanguage", .{});
    exe.root_module.linkFramework("CoreAudio", .{});
    exe.root_module.linkFramework("ServiceManagement", .{});
    exe.root_module.linkSystemLibrary("objc", .{});
    exe.root_module.addLibraryPath(sherpa_dir.path(b, "lib"));
    exe.root_module.linkSystemLibrary("sherpa-onnx-c-api", .{});
    exe.root_module.addRPathSpecial("@executable_path/../Frameworks");
    exe.root_module.addImport("sherpa_onnx", sherpa_c.createModule());
    for ([_][]const u8{ "footy.svg", "active.svg", "loading.svg" }) |icon| {
        exe.root_module.addAnonymousImport(icon, .{ .root_source_file = b.path(b.fmt("assets/{s}", .{icon})) });
    }

    // zig-out/Footy.app: LSUIElement bundle, so `open zig-out/Footy.app` runs it
    // as a menu-bar-only agent with no Dock icon.
    const install_exe = b.addInstallArtifact(exe, .{
        .dest_dir = .{ .override = .{ .custom = "Footy.app/Contents/MacOS" } },
    });
    b.getInstallStep().dependOn(&install_exe.step);
    const plist = std.mem.replaceOwned(u8, b.allocator, @embedFile("macos/Info.plist"), "@VERSION@", version) catch @panic("OOM");
    const plist_file = b.addWriteFiles().add("Info.plist", plist);
    b.getInstallStep().dependOn(&b.addInstallFile(plist_file, "Footy.app/Contents/Info.plist").step);
    b.getInstallStep().dependOn(&b.addInstallFile(b.path("macos/Footy.icns"), "Footy.app/Contents/Resources/Footy.icns").step);
    for ([_][]const u8{ "libsherpa-onnx-c-api.dylib", "libonnxruntime.1.24.4.dylib" }) |lib| {
        const install_lib = b.addInstallFile(sherpa_dir.path(b, b.fmt("lib/{s}", .{lib})), b.fmt("Footy.app/Contents/Frameworks/{s}", .{lib}));
        b.getInstallStep().dependOn(&install_lib.step);
    }

    // Runs the installed bundle so the dylibs in Contents/Frameworks resolve.
    const run_step = b.step("run", "Run the app");
    const run_cmd = std.Build.Step.Run.create(b, "run Footy.app");
    run_cmd.addFileArg(.{ .relative = .{ .base = .install_prefix, .sub_path = "Footy.app/Contents/MacOS/footy" } });
    run_cmd.step.dependOn(b.getInstallStep());
    run_cmd.addPassthruArgs();
    run_step.dependOn(&run_cmd.step);

    // Pure-Zig unit tests (no AppKit): the Markdown-to-speech converter.
    const markdown_tests = b.addTest(.{
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/markdown.zig"),
            .target = target,
            .optimize = optimize,
        }),
    });
    const emoji_tests = b.addTest(.{
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/emoji.zig"),
            .target = target,
            .optimize = optimize,
        }),
    });
    const pieces_tests = b.addTest(.{
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/text_pieces.zig"),
            .target = target,
            .optimize = optimize,
        }),
    });
    const urls_tests = b.addTest(.{
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/urls.zig"),
            .target = target,
            .optimize = optimize,
        }),
    });
    const test_step = b.step("test", "Run unit tests");
    test_step.dependOn(&b.addRunArtifact(urls_tests).step);
    test_step.dependOn(&b.addRunArtifact(pieces_tests).step);
    test_step.dependOn(&b.addRunArtifact(markdown_tests).step);
    test_step.dependOn(&b.addRunArtifact(emoji_tests).step);
}
