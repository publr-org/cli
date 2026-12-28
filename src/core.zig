//! The core both faces share, the `publr` command and Desktop: the command's folder and
//! config, the sites in every listed folder, which Publr each runs, their servers, signed-in
//! links and the helper, and this computer's sign-ins to sites and to Cloud.

pub const config = @import("core/config.zig");
pub const sites = @import("core/sites.zig");
pub const server = @import("core/server.zig");
pub const sign_on = @import("core/sign_on.zig");
pub const helper = @import("core/helper.zig");
pub const versions = @import("core/versions.zig");
pub const project = @import("core/project.zig");
pub const modules = @import("core/modules.zig");
pub const presets = @import("core/presets.zig");
pub const tool_device = @import("core/tool_device.zig");
pub const agent = @import("core/agent.zig");
pub const cloud_tools = @import("core/cloud_tools.zig");
pub const computer = @import("core/computer.zig");
pub const credentials = @import("core/credentials.zig");
pub const remote = @import("core/remote.zig");
pub const login = @import("core/login.zig");
pub const cloud_login = @import("core/cloud_login.zig");
pub const elsewhere = @import("core/elsewhere.zig");
pub const gate = @import("core/gate.zig");
pub const google = @import("core/google.zig");
pub const archive = @import("core/archive.zig");
pub const site_data = @import("core/site_data.zig");
pub const transfer = @import("core/transfer.zig");
pub const links = @import("core/links.zig");
pub const changes = @import("core/changes.zig");
pub const tests_along = @import("core/tests_along.zig");
pub const branch_words = @import("core/branch_words.zig");
pub const skill = @import("core/skill.zig");
pub const tick_list = @import("core/tick_list.zig");
pub const compat = @import("core/compat.zig");
pub const upgrade = @import("core/upgrade.zig");
pub const auto_update = @import("core/auto_update.zig");
pub const site_check = @import("core/site_check.zig");
pub const rename = @import("core/rename.zig");
pub const ports = @import("core/ports.zig");
pub const plan = @import("core/plan.zig");
pub const like = @import("core/like.zig");
pub const router = @import("core/router.zig");
pub const desktop = @import("core/desktop.zig");
pub const command = @import("core/command.zig");

pub const Config = config.Config;
pub const Site = sites.Site;
pub const Sites = sites.Sites;

test {
    @import("std").testing.refAllDecls(@This());
}
