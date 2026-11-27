local core = require("editter.core")

local M = {}

M.setup = function(opts)
  core.setup(opts)

  vim.api.nvim_create_user_command("AI", function(args)
    core.ask(args.args)
  end, { nargs = "*", desc = "Ask AI with current selection/context" })

  if opts.keymap then
    vim.keymap.set({ "n", "v" }, opts.keymap, function()
      vim.ui.input({ prompt = "AI Prompt: " }, function(input)
        if input and input ~= "" then
          core.ask(input)
        end
      end)
    end, { desc = "Ask AI" })
  end
end

M.ask = core.ask

return M