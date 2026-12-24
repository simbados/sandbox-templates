-- Opens every project in its layout. Installed by scripts/install-host.py as
-- ~/.config/rex/workspaces.lua; your own projects stay in ~/.config/rex/init.lua:
--
--   require("workspaces")({
--     { name = "shop" },
--     { name = "blog", serve = "npm run dev" },
--   })
--   rex.bind("alt+cmd+o", "open_project")
--
-- A project in ~/projects with kit `all` needs only its folder name: { name = "new-app" }
-- Optional:
--   serve    server command, runs in the sandbox in its own tab
--   watcher  command on the Mac in its own tab, with an empty shell beside it: "npm run watch"
--            is typed as it is, { "npm", "run", "watch" } gets quoted where needed
--   kit      what sbx-up gets (default: "all")
--   agents   panes in the first tab: left, right top, right bottom (default: claude, codex
--            and antigravity for "all", else the kit itself)
--   path     project folder (default: ~/projects/NAME); a leading ~/ works here and in mount
--   mount    extra folder, read-only in the sandbox
--   sandbox  its name in `sbx ls` (default: as sbx-up names it, from the folder and the kit);
--            needed only if path is a symlink to a folder with another name

local HOME = os.getenv("HOME")
local SHELL = os.getenv("SHELL") or "/bin/zsh"
local PATH = HOME .. "/.local/bin:/opt/homebrew/bin:/usr/local/bin:"
  .. (os.getenv("PATH") or "/usr/bin:/bin")

-- Runs a program on the Mac and returns its output, or fails the action.
local function exec(argv)
  local r, err = rex.exec(argv, { timeout = 30, env = { PATH = PATH } })
  if not r then error(argv[1] .. ": " .. tostring(err), 0) end
  if not r.ok then
    error(argv[1] .. " " .. (argv[2] or "") .. " failed: " .. r.stderr, 0)
  end
  return r.stdout
end

local function exec_json(argv)
  local value, err = rex.json.decode(exec(argv))
  if not value then error("unreadable output of " .. argv[1] .. " " .. argv[2] .. ": " .. tostring(err), 0) end
  return value
end

-- A session is called "shop (opening)" until its layout is complete, so one that failed
-- halfway is never taken for an open project.
local OPENING = " (opening)"

local function find_session(label)
  for _, s in ipairs(exec_json({ "rex", "ls", "--json" }).sessions or {}) do
    if s.label == label then return s.session_id end
  end
end

-- Ends every session with one of these labels: { ["shop"] = true, ... }
local function kill_sessions(labels)
  for _, s in ipairs(exec_json({ "rex", "ls", "--json" }).sessions or {}) do
    if s.label and labels[s.label] then exec({ "rex", "kill", s.session_id }) end
  end
end

local function sandbox_exists(name)
  for line in exec({ "sbx", "ls", "-q" }):gmatch("[^\r\n]+") do
    if line == name then return true end
  end
  return false
end

-- { "sbx-up", "all" } => sbx-up all; words with other characters get single quotes,
-- which fish, zsh and bash read the same way.
local function shell_line(command)
  if type(command) == "string" then
    if command:find("%c") then error("line breaks don't work in: " .. command, 0) end
    return command
  end
  local words = {}
  for _, w in ipairs(command) do
    if w:find("['\\%c]") then error("quotes, backslashes and line breaks don't work in: " .. w, 0) end
    words[#words + 1] = w:match("^[%w%./,_-]+$") and w or "'" .. w .. "'"
  end
  return table.concat(words, " ")
end

-- `sbx-up -y -C all claude PATH`: -C continues the last conversation.
local function agent_cmd(p, agent)
  local cmd = { "sbx-up", "-y", "-C", p.kit }
  if p.kit ~= agent then cmd[#cmd + 1] = agent end
  cmd[#cmd + 1] = p.path
  return cmd
end

-- Through sbx-up, not `sbx exec`: `sbx-up rebuild-open` refuses exec commands it doesn't know.
local function serve_cmd(p)
  return { "sbx-up", "-y", p.kit, p.path, "--", "-lc", p.serve }
end

-- Opens a shell in a new tab, or next to the block `beside`: "right" of it or "below" it.
-- Returns the block ID.
local function add_shell(session, p, label, beside, direction)
  local argv = { "rex", "run", "-s", session, "--cwd", p.path, "--label", label,
                 "--focus=false", "--json" }
  if beside then
    for _, a in ipairs({ "-b", beside, "--split", direction }) do argv[#argv + 1] = a end
  end
  for _, a in ipairs({ "--", SHELL, "-l" }) do argv[#argv + 1] = a end
  local out = exec_json(argv)
  local block = out.block_ids and out.block_ids[1]
  if not block then error("rex run returned no block ID", 0) end
  return block
end

local function expand(path)
  if type(path) == "string" and path:sub(1, 2) == "~/" then return HOME .. path:sub(2) end
  return path
end

-- Fails for a project that rr and sbx-up would misread: a relative path means another folder in
-- each of them, and a tab or line break would split its line in the export.
local function check(p)
  for _, field in ipairs({ "name", "kit", "path", "mount", "sandbox" }) do
    local value = p[field]
    if value and (type(value) ~= "string" or value:find("%c")) then
      error("workspaces: " .. field .. " of " .. ("%q"):format(p.name) .. " must be text without tabs or line breaks", 0)
    end
  end
  for _, field in ipairs({ "path", "mount" }) do
    if p[field] and p[field]:sub(1, 1) ~= "/" then
      error("workspaces: " .. field .. " of " .. p.name .. " must start with / or ~/: " .. p[field], 0)
    end
  end
end

-- The same rules as sandbox_name and list_flavor in lib/sandbox.sh.
--   sandbox_name("/Users/me/projects/My_App", "claude,antigravity")  =>  my-app-antigravity.claude
local function sandbox_name(path, kit)
  local slug = path:gsub("/+$", ""):match("[^/]*$"):lower():gsub("[^a-z0-9.-]", "-")
    :gsub("^[^a-z0-9]+", ""):gsub("%-%-+", "-"):gsub("%-$", "")
  if slug == "" then slug = "project" end
  if slug == "sealed" or slug:sub(1, 7) == "sealed-" then slug = "project-" .. slug end
  local agents, seen = {}, {}
  for agent in kit:gmatch("[^,.]+") do
    if not seen[agent] then agents[#agents + 1] = agent end
    seen[agent] = true
  end
  table.sort(agents)
  return slug .. "-" .. table.concat(agents, ".")
end

-- Every pane is a normal shell with the command typed into it, so the shell and any error
-- message stay when the command ends.
local function open_fresh(p)
  if not sandbox_exists(p.sandbox) then
    error(p.sandbox .. " doesn't exist yet: run rr to create it", 0)
  end
  -- Before anything opens or starts, so a command that can't be typed leaves nothing half open.
  local agents = {}
  for i, agent in ipairs(p.agents) do agents[i] = shell_line(agent_cmd(p, agent)) end
  local serve = p.serve and shell_line(serve_cmd(p))
  local watch = p.watcher and shell_line(p.watcher)

  kill_sessions({ [p.name .. OPENING] = true })
  local session = exec_json({ "rex", "new", p.name .. OPENING, "--cwd", p.path, "--json" }).session_id
  if not session then error("rex new returned no session ID", 0) end
  local first = exec({ "rex", "block", "ls", "-s", session, "-q", "--short=false" }):match("%S+")
  if not first then error("no terminal in the new session " .. p.name, 0) end

  local typed = { { first, agents[1] } }
  local beside, direction = first, "right"
  for i = 2, #p.agents do
    beside = add_shell(session, p, p.agents[i], beside, direction)
    direction = "below"
    typed[#typed + 1] = { beside, agents[i] }
  end
  if serve then
    typed[#typed + 1] = { add_shell(session, p, "server"), serve }
  end
  if watch then
    local watcher = add_shell(session, p, "watcher")
    add_shell(session, p, "manual", watcher, "right")
    typed[#typed + 1] = { watcher, watch }
  end

  exec({ "sleep", "1" }) -- let the shells start
  for _, t in ipairs(typed) do
    exec({ "rex", "send", "-s", session, "-b", t[1], t[2] })
    exec({ "rex", "send-key", "-s", session, "-b", t[1], "enter" })
  end
  exec({ "rex", "session", "rename", session, p.name })
  return session
end

return function(projects)
  for _, p in ipairs(projects) do
    if type(p.name) ~= "string" then error("workspaces: a project has no name", 0) end
    p.kit = p.kit or "all"
    check({ name = p.name, kit = p.kit, path = expand(p.path), mount = expand(p.mount), sandbox = p.sandbox })
    p.path = expand(p.path) or HOME .. "/projects/" .. p.name
    p.mount = expand(p.mount)
    p.agents = p.agents or (p.kit == "all" and { "claude", "codex", "antigravity" } or { p.kit })
    p.sandbox = p.sandbox or sandbox_name(p.path, p.kit)
  end

  rex.action{
    name = "open_project",
    title = "Open Project",
    category = "Projects",
    run = function()
      local items, by_name = {}, {}
      for _, p in ipairs(projects) do
        items[#items + 1] = { id = p.name, subtitle = p.kit }
        by_name[p.name] = p
      end
      local p = by_name[rex.ui.pick{ title = "Open project", items = items } or ""]
      if not p then return end
      rex.client.queue("session.select", { session_id = find_session(p.name) or open_fresh(p) })
    end,
  }

  -- The next three are for rr.fish.
  -- Writes one line per project: name, kit, path, mount (may be empty) and sandbox, separated by tabs.
  -- The last line is "end", so rr notices a list that was cut off.
  rex.action{
    name = "export_projects",
    title = "Export Project List",
    category = "Projects",
    args = { file = "string" },
    run = function(_, args)
      local f, err = io.open(args.file, "w")
      if not f then error(err, 0) end
      local lines = {}
      for _, p in ipairs(projects) do
        lines[#lines + 1] = table.concat({ p.name, p.kit, p.path, p.mount or "", p.sandbox }, "\t")
      end
      lines[#lines + 1] = "end\n"
      local ok, write_err = f:write(table.concat(lines, "\n"))
      local closed, close_err = f:close() -- a full disk may only show here
      if not (ok and closed) then error("export failed: " .. tostring(write_err or close_err), 0) end
    end,
  }

  rex.action{
    name = "close_projects",
    title = "Close All Projects",
    description = "Ends every project session and what runs in it.",
    category = "Projects",
    run = function()
      local labels = {}
      for _, p in ipairs(projects) do
        labels[p.name] = true
        labels[p.name .. OPENING] = true
      end
      kill_sessions(labels)
    end,
  }

  -- rex do open_named project=shop
  rex.action{
    name = "open_named",
    title = "Open Project by Name",
    category = "Projects",
    args = { project = "string" },
    run = function(_, args)
      for _, p in ipairs(projects) do
        if p.name == args.project then
          if not find_session(p.name) then open_fresh(p) end
          return
        end
      end
      error("no project named " .. args.project .. " in init.lua", 0)
    end,
  }
end
