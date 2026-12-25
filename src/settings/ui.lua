-- Settings UI: the buttons in the Plugin Hub settings layer, and the
-- settings controls rendered in "simple" mode in the Plugin Hub content
-- layer and in "advanced" mode in a PrettyUI window.

local debouncer = require("src/debouncer")
local persist = require("src/settings/persist")

local M = {}

local settings = persist.settings

---@alias SettingsHost PrettyUI.Window|PrettyUI.SimpleView
---@alias SettingsMode "simple"|"advanced"

---@class SettingsSection
---@field title string
---@field simple? boolean Show in both modes
---@field build fun(host: SettingsHost): fun()? Adds controls; may return a cleanup.

---@class SettingsView
---@field cleanup fun() Runs every section cleanup.
---@field destroy fun() Runs cleanup and destroys the host.
---@field rebuild fun() Mounts the view again with the current settings.

---@type table<SettingsMode, SettingsView>
local views = {}

local COLOUR_PICKERS = {
    { kind = "dive",   label = "Dive" },
    { kind = "hover",  label = "Hover" },
    { kind = "surge",  label = "Surge" },
    { kind = "escape", label = "Escape" },
}

---@class SettingsCheckbox
---@field text string
---@field key string Name of the boolean setting the checkbox toggles.

-- Adds a group of checkboxes to host, each toggling a boolean setting.
---@param host SettingsHost
---@param checkboxes SettingsCheckbox[]
local function addCheckboxes(host, checkboxes)
    local options = {}
    for i, checkbox in ipairs(checkboxes) do
        options[i] = { text = checkbox.text, value = checkbox.key, selected = settings[checkbox.key] }
    end

    host:AddCheckboxButton(options, {
        onChange = function(_, _, changed, selected)
            if type(settings[changed]) ~= "boolean" then return end
            settings[changed] = selected
            persist.saveSettings()
        end,
    })
end

-- Settings sections in display order.
---@type SettingsSection[]
local SECTIONS = {
    {
        title = "Overlays",
        simple = true,
        build = function(host)
            addCheckboxes(host, {
                { text = "Surge tiles",  key = "showSurge" },
                { text = "Escape tiles", key = "showEscape" },
                { text = "Dive tiles",   key = "showDive" },
            })
        end,
    },
    {
        title = "Dive tiles",
        build = function(host)
            host:AddRadioButton({
                { text = "All diveable tiles",   value = "all" },
                { text = "Outer perimeter only", value = "perimeter" },
                { text = "Perimeter edges only", value = "edges" },
            }, {
                selectedValue = settings.diveMode,
                onChange = function(_, value)
                    settings.diveMode = value
                    persist.saveSettings()
                end,
            })
            addCheckboxes(host, {
                { text = "Hover tile",               key = "showHover" },
                { text = "Dive facing arrows",       key = "showArrows" },
                { text = "Hide dive tiles behind",   key = "hideBehind" },
                { text = "Surge follows Hover Tile", key = "surgeFollowsHover" },
            })
        end,
    },
    {
        title = "Tile appearance",
        build = function(host)
            addCheckboxes(host, {
                { text = "Ignore depth", key = "ignoreDepth" },
            })

            host:AddText("Height offset")
            host:AddSlider({
                min = 0,
                max = 100,
                step = 1,
                value = settings.heightOffset,
                onChange = function(_, value)
                    debouncer.debounce("heightOffset", 0.2, function()
                        persist.setHeightOffset(value)
                    end)
                end,
            })
        end,
    },
    {
        title = "Tile opacity",
        build = function(host)
            host:AddText("Edge opacity")
            host:AddSlider({
                min = 0,
                max = 100,
                step = 1,
                value = settings.edgeOpacity,
                onChange = function(_, value)
                    debouncer.debounce("edgeOpacity", 0.2, function()
                        persist.setOpacity("edgeOpacity", value)
                    end)
                end,
            })

            host:AddText("Fill opacity")
            host:AddSlider({
                min = 0,
                max = 100,
                step = 1,
                value = settings.fillOpacity,
                onChange = function(_, value)
                    debouncer.debounce("fillOpacity", 0.2, function()
                        persist.setOpacity("fillOpacity", value)
                    end)
                end,
            })
        end,
    },
    {
        title = "Tile colours",
        build = function(host)
            local pickers = {}
            for _, entry in ipairs(COLOUR_PICKERS) do
                pickers[#pickers + 1] = host:AddColourPicker({
                    value = settings[entry.kind .. "Colour"],
                    alphaSlider = true,
                    windowTitle = entry.label .. " tile colour",
                    onChange = function(_, value)
                        persist.setColour(entry.kind, value)
                    end,
                })
                host:AddText({ text = entry.label, inline = true })
            end

            -- Closes the colour picker popups, which live outside host.
            return function()
                for _, picker in ipairs(pickers) do
                    picker:Close()
                end
            end
        end,
    },
}

-- Renders the sections for mode into host; simple mode ends with a button
-- that opens the advanced window.
---@param host SettingsHost
---@param mode SettingsMode
---@return fun() cleanup
local function renderControls(host, mode)
    local cleanups = {}

    for _, section in ipairs(SECTIONS) do
        if mode == "advanced" or section.simple then
            host:AddTitle(section.title)
            cleanups[#cleanups + 1] = section.build(host)
        end
    end

    if mode == "simple" then
        host:AddSimpleButton("Advanced", function()
            M.openSettings()
        end)
    end

    return function()
        for _, cleanup in ipairs(cleanups) do
            pcall(cleanup)
        end
    end
end

-- Destroys the view mounted for mode, if any.
---@param mode SettingsMode
local function unmount(mode)
    local view = views[mode]
    views[mode] = nil
    if view then view.destroy() end
end

-- Mounts the settings view for mode, replacing one already mounted.
---@param mode SettingsMode
---@param createHost fun(onClosed: fun()): SettingsHost onClosed is for hosts that close themselves.
local function mount(mode, createHost)
    unmount(mode)

    ---@type SettingsView
    local view = {}
    local host = createHost(function()
        if views[mode] ~= view then return end
        views[mode] = nil
        view.cleanup()
    end)
    view.cleanup = renderControls(host, mode)

    -- The client may already have destroyed the host's parent layer.
    view.destroy = function()
        view.cleanup()
        pcall(host.Destroy, host)
    end
    view.rebuild = function()
        mount(mode, createHost)
    end

    views[mode] = view
end

-- Destroys every settings view.
function M.destroy()
    for mode in pairs(views) do
        unmount(mode)
    end
end

-- Opens the advanced settings window, replacing one already open.
function M.openSettings()
    mount("advanced", function(onClosed)
        local parent = ui.Interfaces:GetComponent(id.Component.TOPLEVEL_V2__GAME_AREA)
        return prettyui.Window.new(parent, {
            title = "Dive Overlay Settings",
            x = 800,
            y = 200,
            width = 330,
            height = 415,
            resizable = true,
            minWidth = 280,
            minHeight = 140,
            scrollable = true,
            destroyOnClose = true,
            onClose = onClosed,
        })
    end)
end

-- Renders simple settings into the Plugin Hub content layer.
---@param parent ui.Component
function M.buildContent(parent)
    mount("simple", function()
        return prettyui.SimpleView.new(parent, {
            x = 0,
            y = 0,
            width = 0,
            height = 0,
            widthAnchor = 1.0,
            heightAnchor = 1.0,
            scrollable = true,
        })
    end)
end

-- Resets all settings to defaults and rebuilds the mounted views on the
-- next Logic tick. A view whose parent layer is gone stays unmounted.
function M.resetToDefaults()
    persist.resetSettings()
    debouncer.debounce("rebuildSettingsViews", 0, function()
        local mounted = {}
        for _, view in pairs(views) do
            mounted[#mounted + 1] = view
        end
        for _, view in ipairs(mounted) do
            pcall(view.rebuild)
        end
    end)
end

-- Adds a button to parent that opens the PrettyUI settings window.
---@param parent ui.Component
local function addOpenSettingsButton(parent)
    local button = ui.Button.new(parent)
    button.stylesheetID = id.StyleSheet.BUTTON_DEFAULT
    button.label = "Open Settings"
    button:SetPos(12, 20)
    button:SetSize(200, 36)

    button:Subscribe(ui.Hook.ONBUTTONPRESSED, function()
        M.openSettings()
    end)
end

-- Builds the Plugin Hub settings layer: Open Settings and Reset buttons.
---@param parent ui.Component
function M.buildSettings(parent)
    addOpenSettingsButton(parent)

    local resetButton = ui.Button.new(parent)
    resetButton.stylesheetID = id.StyleSheet.BUTTON_DEFAULT
    resetButton.label = "Reset to Defaults"
    resetButton:SetPos(12, 64)
    resetButton:SetSize(200, 36)

    resetButton:Subscribe(ui.Hook.ONBUTTONPRESSED, function()
        M.resetToDefaults()
    end)
end

return M
