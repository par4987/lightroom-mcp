return {
    LrSdkVersion = 8.0,
    LrSdkMinimumVersion = 8.0,

    LrToolkitIdentifier = 'com.lightroom.mcp',
    LrPluginName = "Lightroom MCP AI",

    LrPluginInfoUrl = "https://github.com/par4987/lightroom-mcp",

    VERSION = { major=3, minor=4, revision=0, build=0 },

    LrPluginInfoProvider = 'PluginInfoProvider.lua',
    LrInitPlugin = 'PluginInit.lua',
    -- Declares the private per-photo fields used by set_ai_metadata /
    -- get_ai_metadata; without it Lightroom refuses property access.
    LrMetadataProvider = 'AiMetadataDefinition.lua',
    -- LrForceInitPlugin forces eager load on Lr launch, but ONLY if the
    -- plugin also exposes at least one menu item — see LrLibraryMenuItems
    -- below. Adobe's own remote_control_socket sample uses this pattern.
    LrForceInitPlugin = true,

    LrLibraryMenuItems = {
        {
            title = "Lightroom MCP — Show Status",
            file = "MenuShowStatus.lua",
        },
    },
}
