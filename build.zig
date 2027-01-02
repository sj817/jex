const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});

    const rt_embed_mod = b.createModule(.{
        .root_source_file = b.path("src/runtime/rt-embed.zig"),
        .target = target,
        .optimize = optimize,
    });

    const codegen_mod = b.createModule(.{
        .root_source_file = b.path("src/compiler/backend/codegen.zig"),
        .target = target,
        .optimize = optimize,
    });
    codegen_mod.addImport("rt_embed", rt_embed_mod);

    const codegen_exe = b.addExecutable(.{
        .name = "jex-codegen",
        .root_module = codegen_mod,
    });
    b.installArtifact(codegen_exe);

    const zls_hub_mod = b.createModule(.{
        .root_source_file = b.path("src/runtime/rt-zls-hub.zig"),
        .target = target,
        .optimize = optimize,
    });

    const zls_hub_lib = b.addObject(.{
        .name = "jex-rt-zls-hub",
        .root_module = zls_hub_mod,
    });

    const nanbox_mod = b.createModule(.{
        .root_source_file = b.path("src/runtime/core/value-nanbox.zig"),
        .target = target,
        .optimize = optimize,
    });

    const nanbox_lib = b.addObject(.{
        .name = "jex-value-nanbox",
        .root_module = nanbox_mod,
    });

    const nanbox_tests = b.addTest(.{
        .root_module = nanbox_mod,
    });

    const check = b.step("check", "Typecheck codegen, runtime ZLS hub, and NaN-box module");
    check.dependOn(&codegen_exe.step);
    check.dependOn(&zls_hub_lib.step);
    check.dependOn(&nanbox_lib.step);
    b.getInstallStep().dependOn(check);

    const test_step = b.step("test", "Run Zig unit tests");
    test_step.dependOn(&b.addRunArtifact(nanbox_tests).step);
}
