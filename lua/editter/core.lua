local config = require("editter.config")
local Job = require("plenary.job")

local LOG_FILE = "/tmp/editter.log"

-- Asegura highlights existan (fallback si colorscheme no los define)
vim.api.nvim_set_hl(0, "DiffAdd", { default = true, bg = "#2d4a2d", fg = "#8fec8f" })
vim.api.nvim_set_hl(0, "DiffDelete", { default = true, bg = "#4a2d2d", fg = "#ec8f8f" })
vim.api.nvim_set_hl(0, "DiffChange", { default = true, bg = "#4a4a2d", fg = "#ecec8f" })
vim.api.nvim_set_hl(0, "DiffText", { default = true, bg = "#4a3d2d", fg = "#ecbe8f" })

-- Highlight amarillo fuerte para editter
vim.api.nvim_set_hl(0, "EditterHighlight", { bold = true, bg = "#4a4a00", fg = "#ffff00" })

local function log(level, msg, data)
  local timestamp = os.date("%Y-%m-%d %H:%M:%S")
  local line = string.format("[%s] [%s] %s", timestamp, level:upper(), msg)
  if data then
    line = line .. " | " .. vim.inspect(data)
  end
  local f = io.open(LOG_FILE, "a")
  if f then
    f:write(line .. "\n")
    f:close()
  end
end

local function log_request(messages, tools, body)
  log("debug", "=== REQUEST ===")
  log("debug", "Messages count: " .. #messages)
  for i, m in ipairs(messages) do
    log("debug", "  [" .. i .. "] role=" .. tostring(m.role) .. " len=" .. tostring(#m.content))
    log("debug", "    CONTENT:" .. m.content)
  end
  log("debug", "Tools: " .. vim.inspect(tools))
  log("debug", "Body: " .. body)
end

local function log_response(status, body, return_val)
  log("debug", "=== RESPONSE ===")
  log("debug", "curl return_val: " .. tostring(return_val))
  log("debug", "HTTP status: " .. tostring(status))
  log("debug", "Body length: " .. #body)
  log("debug", "Body: " .. body)
end

local function log_tool_call(tool_call, result)
  log("info", "Tool call: " .. tool_call["function"].name .. " | args: " .. tool_call["function"].arguments)
  log("info", "Tool result: " .. tostring(result))
end

local M = {}

local function get_visual_selection()
  local mode = vim.fn.mode()
  if mode ~= "v" and mode ~= "V" and mode ~= "\22" then
    return nil
  end

  local start_pos = vim.fn.getpos("'<")
  local end_pos = vim.fn.getpos("'>")
  local lines = vim.fn.getline(start_pos[2], end_pos[2])

  if #lines == 0 then
    return nil
  end

  if mode == "v" then
    lines[1] = string.sub(lines[1], start_pos[3])
    lines[#lines] = string.sub(lines[#lines], 1, end_pos[3])
  elseif mode == "\22" then
    for i, line in ipairs(lines) do
      lines[i] = string.sub(line, start_pos[3], end_pos[3])
    end
  end

  return {
    text = table.concat(lines, "\n"),
    start_row = start_pos[2],
    start_col = start_pos[3],
    end_row = end_pos[2],
    end_col = end_pos[3],
    mode = mode,
  }
end

local function get_cursor_position()
  local pos = vim.fn.getcurpos()
  return {
    row = pos[2],
    col = pos[3],
  }
end

local function get_current_buffer()
  return vim.api.nvim_get_current_buf()
end

local function get_buffer_content(bufnr)
  local lines = vim.api.nvim_buf_get_lines(bufnr, 0, -1, false)
  return table.concat(lines, "\n"), #lines
end

local function get_filetype(bufnr)
  return vim.api.nvim_get_option_value("filetype", { buf = bufnr })
end

-- Devuelve una ventana de ~500 líneas alrededor del cursor (250 antes + 249 después).
-- Si estamos al final del archivo y no llegan a 500, expande hacia atrás mostrando más líneas previas.
local function get_buffer_window(bufnr, cursor_row, total_lines)
  local before = 250
  local after = 249
  local start_line = math.max(1, cursor_row - before)
  local end_line = math.min(total_lines, cursor_row + after)

  local shown = end_line - start_line + 1
  if shown < 500 then
    start_line = math.max(1, end_line - 499)
  end

  local lines = vim.api.nvim_buf_get_lines(bufnr, start_line - 1, end_line, false)
  return lines, start_line, end_line
end

local function build_messages(prompt, bufnr, selection)
  local system_prompt = config.get("system_prompt")
  local filetype = get_filetype(bufnr)
  local cursor = get_cursor_position()
  local _, total_lines = get_buffer_content(bufnr)

  local messages = {
    {
      role = "system",
      content = system_prompt,
    },
  }

  local context_text = ""
  if selection then
    context_text = context_text
      .. "Selección actual (líneas "
      .. selection.start_row
      .. "-"
      .. selection.end_row
      .. "):\n```\n"
      .. selection.text
      .. "\n```\n\n"
  else
    local lines, start_line, end_line = get_buffer_window(bufnr, cursor.row, total_lines)
    local numbered_lines = {}
    for i, line in ipairs(lines) do
      local actual_line_num = start_line + i - 1
      table.insert(numbered_lines, string.format("%d: %s", actual_line_num, line))
    end
    context_text = context_text
      .. "Contexto del archivo actual ("
      .. filetype
      .. ", "
      .. total_lines
      .. " líneas totales, mostrando líneas "
      .. start_line
      .. "-"
      .. end_line
      .. " alrededor de la línea del cursor "
      .. cursor.row
      .. "):\n```\n"
      .. table.concat(numbered_lines, "\n")
      .. "\n```\n\nIMPORTANTE: El archivo tiene EXACTAMENTE "
      .. total_lines
      .. " líneas. Las líneas mostradas son del "
      .. start_line
      .. " al "
      .. end_line
      .. ". Al usar edit_buffer, start_line y end_line deben estar entre 1 y "
      .. total_lines
      .. ". Si reemplazas todo el archivo, usa start_line=1, end_line="
      .. total_lines
      .. "."
  end

  table.insert(messages, {
    role = "user",
    content = context_text
      .. "Posición del cursor: línea "
      .. cursor.row
      .. ", columna "
      .. cursor.col
      .. "\n\nInstrucción: "
      .. prompt,
  })

  return messages
end

local function get_tools(total_lines)
  return {
    {
      type = "function",
      ["function"] = {
        name = "edit_buffer",
        description = "Reemplaza un rango de líneas en el buffer actual con nuevo contenido. El archivo tiene "
          .. total_lines
          .. " líneas totales. start_line y end_line deben estar entre 1 y "
          .. total_lines
          .. ". Para reemplazar todo el archivo, usa start_line=1, end_line="
          .. total_lines
          .. ".",
        parameters = {
          type = "object",
          properties = {
            start_line = {
              type = "integer",
              description = "Línea inicial (1-indexed) del rango a reemplazar. Mínimo 1, máximo " .. total_lines,
            },
            end_line = {
              type = "integer",
              description = "Línea final (1-indexed) del rango a reemplazar. Mínimo start_line, máximo " .. total_lines,
            },
            new_content = {
              type = "string",
              description = "Nuevo contenido para reemplazar el rango. Incluye saltos de línea si son múltiples líneas.",
            },
          },
          required = { "start_line", "end_line", "new_content" },
        },
      },
    },
    {
      type = "function",
      ["function"] = {
        name = "insert_at_cursor",
        description = "Inserta contenido en la posición actual del cursor sin reemplazar nada.",
        parameters = {
          type = "object",
          properties = {
            content = {
              type = "string",
              description = "Contenido a insertar en la posición del cursor",
            },
          },
          required = { "content" },
        },
      },
    },
  }
end

local ns_diff = vim.api.nvim_create_namespace("editter_diff")

local function show_diff_inline(bufnr, old_lines, new_lines, start_line, end_line)
  log("debug", "show_diff_inline called", { bufnr = bufnr, start_line = start_line, end_line = end_line, old_lines = old_lines, new_lines = new_lines })
  -- Limpia highlights previos
  vim.api.nvim_buf_clear_namespace(bufnr, ns_diff, 0, -1)

  local max_len = math.max(#old_lines, #new_lines)
  local line_offset = start_line - 1

  for i = 1, max_len do
    local old_line = old_lines[i]
    local new_line = new_lines[i]
    local buf_line = line_offset + i - 1

    log("debug", "Processing line", { i = i, buf_line = buf_line, old = old_line, new = new_line })

    local hl_group = "DiffChange"
    if old_line and not new_line then
      hl_group = "DiffDelete"
    elseif new_line and not old_line then
      hl_group = "DiffAdd"
    end

    -- Solo procesa líneas que existen en el buffer actual
    local buf_line_count = vim.api.nvim_buf_line_count(bufnr)
    if buf_line < buf_line_count then
      -- Resalta la línea completa en amarillo
      vim.api.nvim_buf_add_highlight(bufnr, ns_diff, "DiffChange", buf_line, 0, -1)
      -- También extmark para asegurar visibility
      vim.api.nvim_buf_set_extmark(bufnr, ns_diff, buf_line, 0, {
        line_hl_group = "DiffChange",
        priority = 100,
      })
    end
  end

  -- Se borra automáticamente a los 5 segundos
  vim.defer_fn(function()
    if vim.api.nvim_buf_is_valid(bufnr) then
      vim.api.nvim_buf_clear_namespace(bufnr, ns_diff, 0, -1)
    end
  end, 5000)

  log("debug", "show_diff_inline completed")
end

local function execute_tool_call(bufnr, tool_call, selection)
  local fn = tool_call["function"]
  local args = vim.json.decode(fn.arguments)

  if fn.name == "edit_buffer" then
    -- Captura líneas ANTES del cambio
    local old_lines = vim.api.nvim_buf_get_lines(bufnr, args.start_line - 1, args.end_line, false)
    local lines = vim.split(args.new_content, "\n", { plain = true })
    vim.api.nvim_buf_set_text(bufnr, args.start_line - 1, 0, args.end_line - 1, -1, lines)
    -- Captura líneas DESPUÉS del cambio
    local new_lines = vim.api.nvim_buf_get_lines(bufnr, args.start_line - 1, args.start_line - 1 + #lines, false)
    -- Muestra diff inline
    vim.schedule(function()
      show_diff_inline(bufnr, old_lines, new_lines, args.start_line, args.end_line)
    end)
    return "Editado líneas " .. args.start_line .. "-" .. args.end_line
  elseif fn.name == "insert_at_cursor" then
    local cursor = get_cursor_position()
    local lines = vim.split(args.content, "\n", { plain = true })
    vim.api.nvim_buf_set_text(bufnr, cursor.row - 1, cursor.col - 1, cursor.row - 1, cursor.col - 1, lines)
    local new_lines = vim.api.nvim_buf_get_lines(bufnr, cursor.row - 1, cursor.row - 1 + #lines, false)
    vim.schedule(function()
      show_diff_inline(bufnr, {}, new_lines, cursor.row, cursor.row + #lines - 1)
    end)
    return "Insertado en cursor (línea " .. cursor.row .. ")"
  end

  return "Tool no reconocida: " .. fn.name
end

local function make_request(prompt, bufnr, selection, callback)
  local api_config = config.get("api")
  local messages = build_messages(prompt, bufnr, selection)
  local _, total_lines = get_buffer_content(bufnr)
  local tools = get_tools(total_lines)

  local body = vim.json.encode({
    model = api_config.model,
    messages = messages,
    tools = tools,
    tool_choice = "auto",
    temperature = 0.2,
    max_tokens = 4000,
  })

  log_request(messages, tools, body)

  Job:new({
    command = "curl",
    args = {
      "-s",
      "-X",
      "POST",
      api_config.endpoint,
      "-H",
      "Content-Type: application/json",
      "-H",
      "Authorization: Bearer " .. api_config.api_key,
      "-d",
      body,
      "--max-time",
      tostring(math.floor(api_config.timeout / 1000)),
    },
    on_exit = function(j, return_val)
      local result = table.concat(j:result(), "")
      vim.schedule(function()
        log_response(return_val, result, return_val)

        if return_val ~= 0 then
          log("error", "curl failed", { return_val = return_val, result = result })
          callback(false, "curl error: " .. result)
          return
        end

        local ok, data = pcall(vim.json.decode, result)
        if not ok or not data.choices or not data.choices[1] then
          log("error", "Invalid JSON response", { result = result })
          callback(false, "Invalid response: " .. result)
          return
        end

        local choice = data.choices[1]
        local msg = choice.message

        log("debug", "=== MODEL THINKING / RESPONSE ===")
        log("debug", "Finish reason: " .. tostring(choice.finish_reason))
        if msg.reasoning then
          log("debug", "MODEL REASONING: " .. tostring(msg.reasoning))
        end
        if msg.thinking then
          log("debug", "MODEL THINKING: " .. tostring(msg.thinking))
        end
        if msg.reasoning_content then
          log("debug", "MODEL REASONING_CONTENT: " .. tostring(msg.reasoning_content))
        end
        if msg.content then
          local content_str = tostring(msg.content)
          log("debug", "MODEL CONTENT: " .. content_str)
        else
          log("debug", "MODEL CONTENT: (vacío)")
        end

        if msg.tool_calls and #msg.tool_calls > 0 then
          local results = {}
          for _, tool_call in ipairs(msg.tool_calls) do
            local res = execute_tool_call(bufnr, tool_call, selection)
            log_tool_call(tool_call, res)
            table.insert(results, res)
          end
          callback(true, table.concat(results, "; "))
        elseif msg.content then
          local text = tostring(msg.content)
          if selection then
            local lines = vim.split(text, "\n", { plain = true })
            vim.api.nvim_buf_set_text(
              bufnr,
              selection.start_row - 1,
              selection.start_col - 1,
              selection.end_row - 1,
              selection.end_col - 1,
              lines
            )
          else
            local cursor = get_cursor_position()
            local lines = vim.split(text, "\n", { plain = true })
            vim.api.nvim_buf_set_text(bufnr, cursor.row - 1, cursor.col - 1, cursor.row - 1, cursor.col - 1, lines)
          end
          callback(true, "Completado (texto directo)")
        else
          callback(false, "Respuesta vacía del modelo")
        end
      end)
    end,
  }):start()
end

function M.ask(prompt)
  if not prompt or prompt == "" then
    vim.ui.input({ prompt = "Prompt: " }, function(input)
      if input and input ~= "" then
        vim.cmd("redraw") -- limpia el prompt visual
        M.ask(input)
      end
    end)
    return
  end

  -- Limpia cmdline si vino de :AI comando
  vim.cmd("redraw")

  local bufnr = get_current_buffer()
  local selection = get_visual_selection()

  vim.notify("Enviando request a la API...", vim.log.levels.INFO)

  make_request(prompt, bufnr, selection, function(ok, result)
    vim.schedule(function()
      if not ok then
        vim.notify("Error: " .. tostring(result), vim.log.levels.ERROR)
        return
      end
      vim.notify(result, vim.log.levels.INFO)
    end)
  end)
end

function M.setup(opts)
  config.setup(opts)
end

return M