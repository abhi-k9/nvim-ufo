---@class UfoConfig
---@field provider_selector? UfoProviderSelector|(UfoProviderEnum|function)[]
---@field open_fold_hl_timeout? number
---@field close_fold_kinds? UfoFoldingRangeKind[] Legacy input, normalized into close_fold_kinds_for_ft.default.
---@field close_fold_kinds_for_ft? table<string, UfoFoldingRangeKind[]>
---@field close_fold_current_line_for_ft? table<string, boolean>
---@field fold_virt_text_handler? UfoFoldVirtTextHandler A global virtual text handler, reference to `ufo.setFoldVirtTextHandler`
---@field enable_get_fold_virt_text? boolean
---@field override_foldtext? boolean
---@field preview? table

-- Callers may omit any option. Internal consumers always receive these
-- tables after merging defaults and validating the result.
---@class UfoResolvedConfig: UfoConfig
---@field close_fold_kinds_for_ft table<string, UfoFoldingRangeKind[]>
---@field preview table
local def = {
    open_fold_hl_timeout = 400,
    provider_selector = nil,
    close_fold_kinds_for_ft = {default = {}},
    close_fold_current_line_for_ft = {default = false},
    fold_virt_text_handler = nil,
    enable_get_fold_virt_text = false,
    override_foldtext = true,
    preview = {
        win_config = {
            border = 'rounded',
            winblend = 12,
            winhighlight = 'Normal:Normal',
            maxheight = 20
        },
        mappings = {
            scrollB = '',
            scrollF = '',
            scrollU = '',
            scrollD = '',
            scrollE = '<C-E>',
            scrollY = '<C-Y>',
            parentFold = '[f',
            childFold = ']f',
            jumpTop = '',
            jumpBot = '',
            close = 'q',
            switch = '<Tab>',
            trace = '<CR>'
        }
    }
}

---@alias UfoProviderEnum
---| 'lsp'
---| 'treesitter'
---| 'indent'
---| 'marker'

---A selector returns one provider or a fallback chain. An empty string disables
---providers for the buffer. Nil selects the default LSP/indent chain.
---@alias UfoProviderSelector fun(bufnr: number, filetype: string, buftype: string): UfoProviderEnum|''|(UfoProviderEnum|function)[]|function|nil

-- Each setup starts from the defaults. Keep the caller's nested tables
-- independent so normalizing disabled mappings cannot mutate their config.
---@param opts UfoConfig
---@return UfoResolvedConfig
local function build(opts)
    vim.validate('opts', opts, 'table')
    ---@type UfoResolvedConfig
    local options = vim.tbl_deep_extend('force', vim.deepcopy(def), vim.deepcopy(opts))
    vim.validate("open_fold_hl_timeout", options.open_fold_hl_timeout, 'number')
    if type(options.provider_selector) ~= 'table' then
        vim.validate('provider_selector', options.provider_selector, 'function', true)
    end
    vim.validate('close_fold_kinds_for_ft', options.close_fold_kinds_for_ft, 'table')
    vim.validate('close_fold_current_line_for_ft', options.close_fold_current_line_for_ft, 'table')
    vim.validate('fold_virt_text_handler', options.fold_virt_text_handler, 'function', true)
    vim.validate('override_foldtext', options.override_foldtext, 'boolean')
    vim.validate('enable_get_fold_virt_text', options.enable_get_fold_virt_text, 'boolean')
    vim.validate('preview', options.preview, 'table')
    vim.validate('preview_mappings', options.preview.mappings, 'table')
    require('ufo.preview.floatwin').validateConfig(options.preview.win_config)

    local preview = options.preview
    for msg, key in pairs(preview.mappings) do
        vim.validate('preview.mappings.' .. msg, key, 'string')
        if key == '' then
            preview.mappings[msg] = nil
        end
    end
    if options.close_fold_kinds and not vim.tbl_isempty(options.close_fold_kinds) then
        vim.notify('Option `close_fold_kinds` in `nvim-ufo` is deprecated, use `close_fold_kinds_for_ft` instead.',
            vim.log.levels.WARN)
        if not (opts.close_fold_kinds_for_ft and opts.close_fold_kinds_for_ft.default) then
            options.close_fold_kinds_for_ft.default = options.close_fold_kinds
        end
    end
    return options
end

return {build = build, options = build({})}
