local M = {}

M.defaults = {
  api = {
    endpoint = "https://api.openai.com/v1/chat/completions",
    model = "gpt-4o-mini",
    api_key = nil,
    timeout = 60000,
  },
  system_prompt = "Eres un asistente de programación experto. Responde solo con código, sin explicaciones ni markdown.",
  keymap = nil,
}

M.options = {}

function M.setup(opts)
  M.options = vim.tbl_deep_extend("force", M.defaults, opts or {})
  if not M.options.api.api_key then
    M.options.api.api_key = vim.env.OPENAI_API_KEY
  end
end

function M.get(key)
  local keys = vim.split(key, ".", { plain = true })
  local val = M.options
  for _, k in ipairs(keys) do
    if type(val) == "table" then
      val = val[k]
    else
      return nil
    end
  end
  return val
end

return M