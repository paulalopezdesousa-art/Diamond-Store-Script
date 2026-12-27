-- DIAMOND STORE | Auto Style + Habilidades
-- Revisao de parada: quatro alvos, respostas completas e confirmacao antes do proximo giro.
-- Giros de habilidade confirmados pelo usuario: Roll(false) / Roll(true).
-- Rollback herdado do original: chamada aceita NAO comprova devolucao de giros.
-- Nao executa nenhum dos monitores de diagnostico e nao instala hooks.

if not game:IsLoaded() then game.Loaded:Wait() end

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local TeleportService = game:GetService("TeleportService")
local RunService = game:GetService("RunService")
local HttpService = game:GetService("HttpService")
local LocalPlayer = Players.LocalPlayer

local STATE_FILE = "DiamondStore_AutoStyle_state.json"
local DEFAULT_LIMIT = 10
local RESULT_TIMEOUT = 10
local UI_STABLE_TIME = 0.25
local NONE = "-- Nenhum --"
local ready = false
local busy = false
local activeRun
local pendingResumeCancelled = false

local function trim(value)
    return tostring(value or ""):match("^%s*(.-)%s*$")
end

local function norm(value)
    return (trim(value):gsub("<[^>]+>", ""):lower():gsub("[^%w]", ""))
end

local function same(a, b)
    local x = norm(a)
    return x ~= "" and x == norm(b)
end

local function defaults()
    return { target = "", targets = { "", "", "", "" }, spinType = "Normal", limit = DEFAULT_LIMIT, rarity = "" }
end

-- Campos antigos de estilo e webhook continuam compativeis.
local state = defaults()
state.webhook = ""
state.webhookEnabled = false
state.ability = defaults()
state.lastMode = "style"
state.resumeMode = ""

local function loadMode(destination, source)
    if type(source) ~= "table" then return end
    if type(source.targets) == "table" then
        for i = 1, 4 do
            destination.targets[i] = type(source.targets[i]) == "string" and trim(source.targets[i]) or ""
        end
    elseif type(source.target) == "string" then
        destination.targets[1] = trim(source.target)
    end
    destination.target = destination.targets[1]
    if source.spinType == "Normal" or source.spinType == "Lucky" then
        destination.spinType = source.spinType
    end
    local limit = tonumber(source.limit)
    if limit and limit == limit and limit ~= math.huge and limit ~= -math.huge then
        destination.limit = math.clamp(math.floor(limit), 1, 100)
    end
    if type(source.rarity) == "string" then destination.rarity = trim(source.rarity) end
end

pcall(function()
    if type(isfile) ~= "function" or type(readfile) ~= "function" or not isfile(STATE_FILE) then return end
    local data = HttpService:JSONDecode(readfile(STATE_FILE))
    if type(data) ~= "table" then return end
    loadMode(state, data)
    loadMode(state.ability, data.ability)
    if type(data.webhook) == "string" then state.webhook = trim(data.webhook) end
    if type(data.webhookEnabled) == "boolean" then state.webhookEnabled = data.webhookEnabled end
    if data.lastMode == "style" or data.lastMode == "ability" then state.lastMode = data.lastMode end
    if data.resumeMode == "style" or data.resumeMode == "ability" then state.resumeMode = data.resumeMode end
end)

local function saveState()
    if type(writefile) ~= "function" then return false end
    return pcall(function() writefile(STATE_FILE, HttpService:JSONEncode(state)) end)
end


-- Painel nativo: sem biblioteca externa; seletores atualizaveis no celular e PC.
local function createNativeWindow(config)
    local gui = Instance.new("ScreenGui")
    gui.Name = "DiamondNativePanel"
    gui.ResetOnSpawn = false
    gui.DisplayOrder = 1000
    gui.ZIndexBehavior = Enum.ZIndexBehavior.Sibling
    gui.Parent = LocalPlayer:WaitForChild("PlayerGui")
    local function create(class, props, parent)
        local object = Instance.new(class)
        for key, value in pairs(props) do object[key] = value end
        object.Parent = parent
        return object
    end
    local navy, blue = Color3.fromRGB(14, 23, 39), Color3.fromRGB(0, 135, 240)
    local function round(object)
        create("UICorner", { CornerRadius = UDim.new(0, 8) }, object)
    end
    local function textButton(parent, caption, size, position)
        local button = create("TextButton", {
            Text = caption, Size = size, Position = position or UDim2.new(),
            BackgroundColor3 = Color3.fromRGB(29, 46, 69), TextColor3 = Color3.new(1, 1, 1),
            Font = Enum.Font.Gotham, TextSize = 14, TextWrapped = true, BorderSizePixel = 0,
        }, parent)
        round(button)
        return button
    end
    local main = create("Frame", {
        AnchorPoint = Vector2.new(0.5, 0.5), Position = UDim2.fromScale(0.5, 0.5),
        Size = UDim2.fromOffset(640, 540), BackgroundColor3 = navy, BorderSizePixel = 0,
    }, gui)
    round(main)
    local scale = create("UIScale", { Scale = 1 }, main)
    local function resize()
        local camera = workspace.CurrentCamera
        if camera then
            local size = camera.ViewportSize
            scale.Scale = math.min(1, size.X * 0.94 / 640, size.Y * 0.9 / 540)
        end
    end
    resize()
    if workspace.CurrentCamera then workspace.CurrentCamera:GetPropertyChangedSignal("ViewportSize"):Connect(resize) end
    create("TextLabel", {
        Text = config.Title, Position = UDim2.fromOffset(16, 8), Size = UDim2.fromOffset(570, 35),
        BackgroundTransparency = 1, TextColor3 = Color3.new(1, 1, 1), Font = Enum.Font.GothamBold,
        TextSize = 19, TextXAlignment = Enum.TextXAlignment.Left,
    }, main)
    local reopen = textButton(gui, "Diamond Store", UDim2.fromOffset(130, 36), UDim2.new(0, 12, 0.5, 0))
    reopen.Visible = false
    textButton(main, "X", UDim2.fromOffset(30, 30), UDim2.fromOffset(601, 8)).Activated:Connect(function()
        main.Visible = false; reopen.Visible = true
    end)
    reopen.Activated:Connect(function() main.Visible = true; reopen.Visible = false end)
    local status = create("TextLabel", {
        Text = "Abra uma aba e escolha ate quatro alvos.", Position = UDim2.fromOffset(14, 465),
        Size = UDim2.fromOffset(612, 65), BackgroundTransparency = 1, TextWrapped = true,
        TextColor3 = Color3.fromRGB(180, 215, 245), TextSize = 13, Font = Enum.Font.Gotham,
    }, main)
    local window = { tabs = {}, overlay = nil }
    function window:Notify(message)
        status.Text = tostring(message.Title) .. "\n" .. tostring(message.Content)
    end
    function window:AddTab(options)
        local index = #self.tabs + 1
        local button = textButton(main, options.Name, UDim2.fromOffset(147, 34), UDim2.fromOffset(14 + (index - 1) * 155, 48))
        local page = create("ScrollingFrame", {
            Position = UDim2.fromOffset(14, 94), Size = UDim2.fromOffset(612, 365),
            BackgroundTransparency = 1, BorderSizePixel = 0, ScrollBarThickness = 5,
            CanvasSize = UDim2.new(), AutomaticCanvasSize = Enum.AutomaticSize.Y,
            ScrollingDirection = Enum.ScrollingDirection.Y, Visible = index == 1,
        }, main)
        create("UIListLayout", { Padding = UDim.new(0, 8), SortOrder = Enum.SortOrder.LayoutOrder }, page)
        local tab = { page = page, button = button }
        table.insert(self.tabs, tab)
        if index == 1 then button.BackgroundColor3 = blue end
        button.Activated:Connect(function()
            for _, item in ipairs(self.tabs) do
                item.page.Visible = item == tab
                item.button.BackgroundColor3 = item == tab and blue or Color3.fromRGB(29, 46, 69)
            end
        end)
        function tab:AddSection(sectionConfig)
            create("TextLabel", {
                Text = sectionConfig.Name, Size = UDim2.new(1, -10, 0, 24), BackgroundTransparency = 1,
                TextColor3 = Color3.fromRGB(90, 195, 255), TextSize = 14, Font = Enum.Font.GothamBold,
            }, page)
            local section = {}
            local function row(name)
                local frame = create("Frame", { Size = UDim2.new(1, -12, 0, 46), BackgroundTransparency = 1 }, page)
                create("TextLabel", {
                    Text = name, Size = UDim2.new(0.47, -8, 1, 0), BackgroundTransparency = 1,
                    TextColor3 = Color3.new(1, 1, 1), TextSize = 13, Font = Enum.Font.Gotham,
                    TextWrapped = true, TextXAlignment = Enum.TextXAlignment.Left,
                }, frame)
                return frame
            end
            function section:AddButton(o)
                local button = textButton(page, o.Name, UDim2.new(1, -12, 0, 38))
                button.Activated:Connect(o.Callback)
                return button
            end
            function section:AddInput(o)
                local frame = row(o.Name)
                local box = create("TextBox", {
                    Position = UDim2.fromScale(0.47, 0), Size = UDim2.fromScale(0.53, 1),
                    Text = tostring(o.Default or ""), PlaceholderText = o.Placeholder or "",
                    BackgroundColor3 = Color3.fromRGB(29, 46, 69), TextColor3 = Color3.new(1, 1, 1),
                    PlaceholderColor3 = Color3.fromRGB(140, 160, 180), Font = Enum.Font.Gotham,
                    TextSize = 13, TextWrapped = true, ClearTextOnFocus = false, BorderSizePixel = 0,
                }, frame)
                round(box)
                box.FocusLost:Connect(function() if o.Callback then o.Callback(box.Text) end end)
                return { SetValue = function(_, value) box.Text = tostring(value) end }
            end
            function section:AddToggle(o)
                local value = o.Default == true
                local button = textButton(page, o.Name .. (value and " : LIGADO" or " : DESLIGADO"), UDim2.new(1, -12, 0, 38))
                button.Activated:Connect(function()
                    value = not value
                    button.Text = o.Name .. (value and " : LIGADO" or " : DESLIGADO")
                    if o.Callback then o.Callback(value) end
                end)
                return button
            end
            function section:AddDropdown(o)
                local frame = row(o.Name)
                local value, values = o.Default, o.Values or {}
                local button = textButton(frame, tostring(value or "-- Nenhum --") .. "  v",
                    UDim2.fromScale(0.53, 1), UDim2.fromScale(0.47, 0))
                local control = {}
                function control:SetValue(nextValue)
                    value = nextValue
                    button.Text = tostring(value) .. "  v"
                end
                function control:SetValues(nextValues) values = nextValues end
                button.Activated:Connect(function()
                    if o.GetValues then
                        local ok, fresh = pcall(o.GetValues)
                        if ok and type(fresh) == "table" then values = fresh end
                    end
                    if window.overlay then window.overlay:Destroy() end
                    local overlay = create("Frame", {
                        Size = UDim2.fromScale(1, 1), BackgroundColor3 = navy,
                        BackgroundTransparency = 0.03, ZIndex = 10,
                    }, main)
                    window.overlay = overlay
                    create("TextLabel", {
                        Text = o.Name .. " - escolha uma opcao", Size = UDim2.fromOffset(540, 44),
                        Position = UDim2.fromOffset(12, 6), BackgroundTransparency = 1,
                        TextColor3 = Color3.new(1, 1, 1), Font = Enum.Font.GothamBold, TextSize = 17,
                    }, overlay)
                    textButton(overlay, "X", UDim2.fromOffset(40, 36), UDim2.fromOffset(582, 10)).Activated:Connect(function()
                        overlay:Destroy(); window.overlay = nil
                    end)
                    local list = create("ScrollingFrame", {
                        Position = UDim2.fromOffset(16, 58), Size = UDim2.fromOffset(608, 460),
                        BackgroundTransparency = 1, BorderSizePixel = 0, ScrollBarThickness = 7,
                        CanvasSize = UDim2.new(), AutomaticCanvasSize = Enum.AutomaticSize.Y,
                        ScrollingDirection = Enum.ScrollingDirection.Y,
                    }, overlay)
                    create("UIListLayout", { Padding = UDim.new(0, 7), SortOrder = Enum.SortOrder.LayoutOrder }, list)
                    for _, item in ipairs(values) do
                        local choice = item
                        local caption = o.LabelFor and o.LabelFor(choice) or tostring(choice)
                        textButton(list, caption, UDim2.new(1, -12, 0, 43)).Activated:Connect(function()
                            control:SetValue(choice)
                            overlay:Destroy(); window.overlay = nil
                            if o.Callback then o.Callback(choice) end
                        end)
                    end
                end)
                return control
            end
            return section
        end
        return tab
    end
    return window
end
local ModernV2 = { Window = function(_, config) return createNativeWindow(config) end }

local Window = ModernV2:Window({
    Title = "Diamond Store | Estilos e Habilidades",
    Content = "Volleyball Legends - Edicao Diamond",
    Color = Color3.fromRGB(0, 160, 255),
    Size = UDim2.fromOffset(590, 450),
    ShowUser = true,
    Search = true,
    -- A persistencia e controlada abaixo, evitando que toggles salvos disparem giros.
    Config = { ConfigFolder = "DiamondStoreStylesAbilities", AutoSave = false },
})

local function notify(title, content, duration)
    pcall(function()
        Window:Notify({ Title = title, Content = content, Duration = duration or 4 })
    end)
end

local modes = {
    style = { key = "style", label = "Estilo", plural = "Estilos", panel = "Styles", service = "StyleService", settings = state },
    ability = { key = "ability", label = "Habilidade", plural = "Habilidades", panel = "Abilities", service = "AbilityService", settings = state.ability },
}

local function panelFor(mode)
    local gui = LocalPlayer:FindFirstChild("PlayerGui")
    local interface = gui and gui:FindFirstChild("Interface")
    local lobby = interface and interface:FindFirstChild("Lobby")
    return lobby and lobby:FindFirstChild(mode.panel)
end

local function getCurrent(mode)
    local panel = panelFor(mode)
    local top = panel and panel:FindFirstChild("TopPanel")
    local label = top and top:FindFirstChild("DisplayName")
    if label and (label:IsA("TextLabel") or label:IsA("TextButton")) then
        local value = trim(label.Text)
        if value ~= "" then return value end
    end
    return nil
end

-- Nomes internos reais; nao supoe traducoes das habilidades secretas.
local function getCatalog(mode)
    local catalog = {}
    local panel = panelFor(mode)
    local rarities = panel and panel:FindFirstChild("RaritiesPanel")
    if not rarities then return catalog end
    for _, object in ipairs(rarities:GetDescendants()) do
        if object.Name == "DisplayName" and (object:IsA("TextLabel") or object:IsA("TextButton")) then
            local name = trim((object.Text:gsub("<[^>]+>", "")))
            if name ~= "" then
                local rarity = object.Parent and object.Parent.Parent
                local secret = false
                local tier
                local ancestor = object.Parent
                while ancestor and ancestor ~= rarities do
                    local category = norm(ancestor.Name)
                    local base = category:gsub("dropdown$", ""):gsub("group$", "")
                    if base == "secret" or base == "secrets" or base == "secreto" or base == "secretos" then tier = "Secret"
                    elseif base == "ultra" then tier = "Ultra"
                    elseif base == "evo" then tier = "Evo" end
                    if tier then
                        secret = true
                        rarity = { Name = tier }
                        break
                    end
                    ancestor = ancestor.Parent
                end
                local internal = object.Parent and object.Parent.Name or name
                local entry = { name = name, id = internal, rarity = rarity and rarity.Name or "", secret = secret }
                catalog[norm(name)] = entry
                if norm(internal) ~= "template" then catalog[norm(internal)] = entry end
            end
        end
    end
    return catalog
end

-- Alvos sao copiados no inicio: editar seletores nao muda a rodada em andamento.
local function targetMatches(run, value)
    if norm(value) == "" then return false end
    local entry = run.catalog[norm(value)]
    return run.targetSet[norm(value)] == true
        or (entry ~= nil and run.targetSet[norm(entry.id)] == true)
end

local function selectedText(settings)
    local names, seen = {}, {}
    for i = 1, 4 do
        local name = trim(settings.targets[i])
        if name ~= "" and not seen[norm(name)] then
            seen[norm(name)] = true
            table.insert(names, name)
        end
    end
    return #names > 0 and table.concat(names, " ou ") or "nenhum"
end

-- Percorre com prazo total; nao trava indefinidamente se o jogo mudar a estrutura.
local function getRemote(serviceName, remoteName, timeout)
    local deadline = os.clock() + (timeout or 5)
    repeat
        local packages = ReplicatedStorage:FindFirstChild("Packages")
        local index = packages and packages:FindFirstChild("_Index")
        if index then
            for _, package in ipairs(index:GetChildren()) do
                if package.Name:match("^sleitnick_knit@") then
                    local knit = package:FindFirstChild("knit")
                    local services = knit and knit:FindFirstChild("Services")
                    local service = services and services:FindFirstChild(serviceName)
                    local rf = service and service:FindFirstChild("RF")
                    local remote = rf and rf:FindFirstChild(remoteName)
                    if remote and remote:IsA("RemoteFunction") then return remote end
                end
            end
        end
        if os.clock() >= deadline then break end
        task.wait(0.1)
    until false
    return nil
end

local function dataRollback(run)
    return pcall(function()
        local remote = getRemote("SettingsService", "UpdateKeybind", 5)
        if not remote or (run and run.cancelled) then return false end
        if run and getCurrent(run.mode) and targetMatches(run, getCurrent(run.mode)) then return false end
        return remote:InvokeServer("MouseButton1", true, "Spike\xE2\x80\x8B\x8F")
    end)
end

local function getRequestFunction()
    if type(request) == "function" then return request end
    if type(http_request) == "function" then return http_request end
    if syn and type(syn.request) == "function" then return syn.request end
    if http and type(http.request) == "function" then return http.request end
    if fluxus and type(fluxus.request) == "function" then return fluxus.request end
end

local function validWebhook(url)
    return url:match("^https://discord%.com/api/webhooks/%d+/[%w_%-]+$")
        or url:match("^https://discordapp%.com/api/webhooks/%d+/[%w_%-]+$")
end

local function getAvatarUrl()
    local ok, avatar = pcall(function()
        local endpoint = "https://thumbnails.roblox.com/v1/users/avatar-headshot?userIds="
            .. tostring(LocalPlayer.UserId) .. "&size=150x150&format=Png&isCircular=false"
        local data = HttpService:JSONDecode(game:HttpGet(endpoint))
        return data and data.data and data.data[1] and data.data[1].imageUrl
    end)
    if ok and type(avatar) == "string" and avatar:match("^https://") then return avatar end
end

local function sendTargetToDiscord(run, obtained)
    -- Captura valores antes da tarefa assincrona; editar outra aba nao muda o aviso.
    if not state.webhookEnabled then return end
    local url = trim(state.webhook)
    if not validWebhook(url) then
        notify("Diamond Store | Discord", "Confira a URL do webhook na aba Discord.")
        return
    end
    local entry = run.catalog[norm(obtained)]
    local rarity = run.rarity ~= "" and run.rarity or (entry and entry.rarity or "")
    if rarity == "" then rarity = "Nao informada" end
    local label = run.mode.label
    local unix = DateTime.now().UnixTimestamp
    task.spawn(function()
        local ok = pcall(function()
            local requestFn = getRequestFunction()
            if not requestFn then
                notify("Diamond Store | Discord", "Seu executor nao suporta HTTP POST.")
                return
            end
            local embed = {
                title = "💎 DIAMOND STORE | Alvo encontrado!",
                description = label .. " selecionado(a) identificado(a) depois de um giro.",
                color = 0x009DFF,
                url = "https://www.roblox.com/users/" .. tostring(LocalPlayer.UserId) .. "/profile",
                fields = {
                    { name = "👤 Conta Roblox", value = tostring(LocalPlayer.DisplayName) .. " (@" .. tostring(LocalPlayer.Name) .. ")", inline = false },
                    { name = "🎯 " .. label, value = tostring(obtained), inline = true },
                    { name = "✨ Raridade", value = rarity, inline = true },
                    { name = "🕒 Horario", value = "<t:" .. tostring(unix) .. ":F>", inline = false },
                },
                footer = { text = "Diamond Store • Volleyball Legends" },
                timestamp = os.date("!%Y-%m-%dT%H:%M:%SZ"),
            }
            local avatar = getAvatarUrl()
            if avatar then embed.thumbnail = { url = avatar } end
            local response = requestFn({
                Url = url, Method = "POST",
                Headers = { ["Content-Type"] = "application/json" },
                Body = HttpService:JSONEncode({ username = "Diamond Store", embeds = { embed }, allowed_mentions = { parse = {} } }),
            })
            local code = type(response) == "table" and tonumber(response.StatusCode or response.Status or response.status)
            notify("Diamond Store | Discord", code and code >= 200 and code < 300
                and "Notificacao enviada!" or "Falha no envio. Confira o webhook e a rede.")
        end)
        if not ok then notify("Diamond Store | Discord", "Falha ao enviar o aviso. Confira a rede e o executor.") end
    end)
end

-- Retornos estruturados e todos os argumentos sao considerados. Nao presume
-- que o primeiro nome recebido e necessariamente o resultado final.
local function resultName(run, ...)
    local fields = run.mode.key == "ability"
        and { "Ability", "ability", "AbilityName", "abilityName", "Name", "name", "Result", "result", "Data", "data" }
        or { "Style", "style", "StyleName", "styleName", "Name", "name", "Result", "result", "Data", "data" }
    local names, seen, remaining = {}, {}, 64
    local function visit(value, depth)
        if depth > 5 or remaining <= 0 then return end
        remaining = remaining - 1
        if type(value) == "string" then
            if targetMatches(run, value) or run.catalog[norm(value)] then
                names[norm(value)] = value
            end
        elseif type(value) == "table" and not seen[value] then
            seen[value] = true
            for _, key in ipairs(fields) do visit(value[key], depth + 1) end
            for index = 1, 4 do visit(value[index], depth + 1) end
        end
    end
    for i = 1, select("#", ...) do visit(select(i, ...), 0) end
    local only, count, target = nil, 0, nil
    for _, value in pairs(names) do
        count = count + 1
        only = value
        if targetMatches(run, value) then target = value end
    end
    -- Havendo alvo em qualquer parte, para conservadoramente em vez de gastar mais.
    if target then return target end
    if count == 1 then return only end
    return nil
end

local function awaitResult(run, hint, before)
    local deadline = os.clock() + RESULT_TIMEOUT
    local baseline = before
    local synced = not run.lastConfirmed or same(before, run.lastConfirmed)
    local candidate, since
    while true do
        if run.cancelled then return "stopped" end
        local current = getCurrent(run.mode)
        if current and targetMatches(run, current) then return "found", current end
        if hint then
            if targetMatches(run, hint) then return "found", hint end
            return "confirmed", hint
        end
        if not synced and same(current, run.lastConfirmed) then
            synced, baseline = true, current
            candidate, since = nil, nil
        elseif synced and current and not same(current, baseline) and run.catalog[norm(current)] then
            -- Somente um nome reconhecido e estavel autoriza outro giro.
            -- Textos temporarios como "Rolling..." nunca contam como resultado.
            if not same(candidate, current) then candidate, since = current, os.clock() end
            if os.clock() - since >= UI_STABLE_TIME then return "confirmed", current end
        else
            candidate, since = nil, nil
        end
        if os.clock() >= deadline then
            return "uncertain", "Resultado nao confirmado em 10s. Parado sem novo giro nem rollback. Confira a tela antes de reiniciar."
        end
        RunService.Heartbeat:Wait()
    end
end

local function runRolls(run)
    local roll = getRemote(run.mode.service, "Roll", 8)
    if not roll then return "error", run.mode.service .. "/Roll nao encontrado." end
    if run.cancelled then return "stopped" end
    for index = 1, run.limit do
        if run.cancelled then return "stopped" end
        local before = getCurrent(run.mode)
        if not before then return "error", "Nome atual indisponivel. Abra a tela de " .. run.mode.plural .. "." end
        if targetMatches(run, before) then return run.done > 0 and "found" or "already", before end
        local reply = table.pack(pcall(function() return roll:InvokeServer(run.spinType == "Lucky") end))
        if run.cancelled then return "stopped" end
        -- Nao repete automaticamente uma chamada cuja execucao pode ter ocorrido.
        if not reply[1] then return "error", "Falha na chamada de giro. Confira o resultado no jogo antes de reiniciar." end
        local hint = resultName(run, table.unpack(reply, 2, reply.n))
        local current = getCurrent(run.mode)
        if current and targetMatches(run, current) then return "found", current end
        if hint and targetMatches(run, hint) then return "found", hint end
        if reply[2] == false then return "rejected", "Giro recusado (saldo, bloqueio ou limite do servidor)." end
        run.done = run.done + 1
        local status, obtained = awaitResult(run, hint, before)
        if status ~= "confirmed" then return status, obtained end
        run.lastConfirmed = obtained
    end
    -- A ultima resposta tambem foi confirmada; reconfere todos os alvos antes de sair.
    local current = getCurrent(run.mode)
    if current and targetMatches(run, current) then return "found", current end
    return "limit", run.done
end

local function stopMode(mode, reset)
    if not ready then pendingResumeCancelled = true end
    if activeRun and activeRun.mode == mode then activeRun.cancelled = true end
    if state.resumeMode == mode.key then state.resumeMode = "" end
    if reset then
        mode.settings.target = ""
        mode.settings.targets = { "", "", "", "" }
        for _, control in ipairs(mode.controls or {}) do control:SetValue(NONE) end
        mode.settings.spinType = "Normal"
        mode.settings.limit = DEFAULT_LIMIT
        mode.settings.rarity = ""
    end
    saveState()
    notify("Diamond Store | " .. mode.plural, reset
        and "Parado e alvo redefinido. Webhook preservado."
        or "Parada solicitada. Um giro ja enviado pode terminar; nao havera novo giro nem rollback.")
end

local function startMode(mode)
    if not ready then return end
    if busy then
        notify("Diamond Store", "Ja existe uma operacao em andamento. Pare e aguarde a conclusao antes de iniciar outra aba.")
        return
    end
    local settings = mode.settings
    if selectedText(settings) == "nenhum" then
        notify("Diamond Store | " .. mode.plural, "Informe o alvo antes de iniciar.")
        return
    end
    if not getCurrent(mode) then
        notify("Diamond Store | " .. mode.plural, "Abra a tela de " .. mode.plural .. " no jogo antes de iniciar.")
        return
    end
    local catalog = getCatalog(mode)
    local targetSet, selected = {}, {}
    for i = 1, 4 do
        local name = trim(settings.targets[i])
        if name ~= "" then
            local entry = catalog[norm(name)]
            if not entry or not entry.secret then
                notify("Diamond Store | " .. mode.plural,
                    "O alvo salvo '" .. name .. "' nao foi encontrado em Secret, Ultra ou Evo. Abra a tela do jogo e selecione novamente.", 7)
                return
            end
            if not targetSet[norm(entry.id)] then
                targetSet[norm(entry.id)] = true
                targetSet[norm(entry.name)] = true
                table.insert(selected, entry.name)
            end
        end
    end
    local run = {
        mode = mode, targets = selected, targetSet = targetSet, target = table.concat(selected, " ou "),
        spinType = settings.spinType, limit = settings.limit, done = 0,
        rarity = settings.rarity,
        catalog = catalog, cancelled = false,
    }
    -- Alvo, tipo e limite ficam fixos durante a rodada; mudancas valem na proxima.
    busy = true
    activeRun = run
    state.lastMode = mode.key
    state.resumeMode = ""
    saveState()
    notify("Diamond Store | " .. mode.plural, "Alvo: " .. run.target .. " | " .. run.spinType)

    task.spawn(function()
        local ok, status, info = pcall(runRolls, run)
        if not ok then
            status, info = "error", "Erro ao ler os dados do jogo. Abra novamente a tela e tente iniciar."
        end
        if run.cancelled then status = "stopped" end

        if status == "found" then
            notify("Diamond Store | Alvo obtido!", tostring(info), 6)
            sendTargetToDiscord(run, info)
        elseif status == "already" then
            notify("Diamond Store", "O alvo ja estava equipado. Nenhum giro ou webhook enviado.", 5)
        elseif status == "limit" or (status == "rejected" and run.done > 0) then
            notify("Diamond Store | " .. mode.plural,
                "Fez " .. run.done .. " giros. Tentando rollback; devolucao nao confirmada.", 5)

            local success, response = dataRollback(run)
            if not run.cancelled then
                if success and response ~= false then
                    state.resumeMode = mode.key
                    local saved = saveState()
                    notify("Diamond Store", saved
                        and "Chamada concluida. Reconectando; reexecute o script para retomar esta aba."
                        or "Reconectando. Salvamento indisponivel: configure o alvo novamente ao entrar.", 6)
                    task.wait(0.2)
                    if not run.cancelled then
                        local teleported = pcall(function() TeleportService:Teleport(game.PlaceId, LocalPlayer) end)
                        if not teleported then
                            state.resumeMode = ""
                            saveState()
                            notify("Diamond Store", "Falha ao reconectar. Giros parados.")
                        end
                    end
                else
                    notify("Diamond Store | Rollback", "A chamada falhou ou foi recusada. Giros parados.")
                end
            end
        elseif status ~= "stopped" then
            notify("Diamond Store | " .. mode.plural, tostring(info or "Operacao interrompida."), 7)
        end
        if run.cancelled then
            state.resumeMode = ""
            saveState()
        end
        activeRun = nil
        busy = false
    end)
end

local function buildModeTab(mode)
    local tab = Window:AddTab({ Name = mode.plural, Icon = "crosshairs", Type = "Double" })
    local section = tab:AddSection({ Name = "DIAMOND STORE | " .. mode.plural:upper(), Position = "Center" })
    local settings = mode.settings
    local catalog, controls = {}, {}
    local function refreshCatalog()
        catalog = getCatalog(mode)
        local values, unique = { NONE }, {}
        for _, entry in pairs(catalog) do
            if entry.secret and not unique[norm(entry.id)] then
                unique[norm(entry.id)] = true
                table.insert(values, entry.name)
            end
        end
        table.sort(values, function(a, b)
            if a == NONE then return b ~= NONE end
            if b == NONE then return false end
            return a:lower() < b:lower()
        end)
        for _, control in ipairs(controls) do control:SetValues(values) end
        return values
    end
    local values = refreshCatalog()
    for index = 1, 4 do
        local slot = index
        local remembered = settings.targets[slot]
        local entry = catalog[norm(remembered)]
        local initial = entry and entry.secret and entry.name or NONE
        if initial ~= NONE then settings.targets[slot] = initial end
        local control = section:AddDropdown({
            Name = "Alvo " .. slot .. (slot > 1 and " (opcional)" or ""),
            Values = values, Default = initial, GetValues = refreshCatalog,
            LabelFor = function(name)
                local found = catalog[norm(name)]
                return found and (found.name .. " [" .. found.rarity .. "]") or name
            end,
            Callback = function(value)
                if not ready then return end
                local selected = value == NONE and "" or tostring(value or "")
                local found = catalog[norm(selected)]
                if selected ~= "" and (not found or not found.secret) then return end
                settings.targets[slot] = found and found.name or ""
                settings.target = settings.targets[1]
                saveState()
            end,
        })
        table.insert(controls, control)
        mode.controls = controls
    end
    section:AddButton({
        Name = "Atualizar lista (Secret / Ultra / Evo)",
        Callback = function()
            local updated = refreshCatalog()
            notify("Diamond Store | " .. mode.plural,
                #updated > 1 and ((#updated - 1) .. " opcoes carregadas nos quatro seletores. Clique em um Alvo para escolher.")
                or "Catalogo ainda nao encontrado. Abra a tela de " .. mode.plural .. " no jogo e clique aqui novamente.", 8)
        end,
    })

    section:AddDropdown({
        Name = "Tipo de giro", Values = { "Normal", "Lucky" },
        Default = settings.spinType, Flag = mode.key .. "_spinType",
        Callback = function(value)
            if not ready or (value ~= "Normal" and value ~= "Lucky") then return end
            settings.spinType = value
            saveState()
        end,
    })
    section:AddInput({
        Name = "Quantidade de giros (1 a 100)", Placeholder = "Digite um inteiro entre 1 e 100",
        Default = tostring(settings.limit), Flag = mode.key .. "_limit_input",
        Callback = function(value)
            if not ready then return end
            local text = trim(value)
            local number = tonumber(text)
            if not text:match("^%d+$") or not number or number < 1 or number > 100 then
                notify("Diamond Store", "Digite um numero inteiro de 1 a 100. Mantido: " .. settings.limit .. ".", 5)
                return
            end
            settings.limit = number
            saveState()
        end,
    })
    section:AddInput({
        Name = "Raridade do alvo (opcional)", Placeholder = "Vazio = buscar no catalogo do jogo",
        Default = settings.rarity, Flag = mode.key .. "_rarity",
        Callback = function(value)
            if not ready then return end
            settings.rarity = trim(value)
            saveState()
        end,
    })
    section:AddButton({ Name = "Iniciar giros", Callback = function() startMode(mode) end })
    section:AddButton({ Name = "Parar giros", Callback = function() stopMode(mode, false) end })
    section:AddButton({ Name = "Parar e redefinir", Callback = function() stopMode(mode, true) end })
    section:AddButton({
        Name = "Ver alvo e configuracao salvos",
        Callback = function()
            notify("Diamond Store | " .. mode.plural,
                "Alvo: " .. selectedText(settings)
                .. " | " .. settings.spinType .. " | Limite: " .. settings.limit
                .. " | Atual: " .. tostring(getCurrent(mode) or "indisponivel"), 7)
        end,
    })
    section:AddButton({
        Name = "Executar rollback manual",
        Callback = function()
            if not ready or busy then
                notify("Diamond Store", "Aguarde a operacao atual terminar.")
                return
            end
            busy = true
            task.spawn(function()
                local success, response = dataRollback()
                busy = false
                notify("Diamond Store | Rollback", success and response ~= false
                    and "Chamada concluida. Isso nao confirma devolucao de giros."
                    or "Chamada falhou ou foi recusada.", 6)
            end)
        end,
    })
end

buildModeTab(modes.style)
buildModeTab(modes.ability)

local discordTab = Window:AddTab({ Name = "Discord", Icon = "bell" })
local discordSection = discordTab:AddSection({ Name = "AVISOS DE ESTILOS E HABILIDADES", Position = "Center" })
discordSection:AddInput({
    Name = "URL do webhook", Placeholder = "https://discord.com/api/webhooks/...",
    Flag = "shared_webhook",
    Callback = function(value)
        if not ready then return end
        state.webhook = trim(value)
        saveState()
        notify("Diamond Store | Discord", "Webhook salvo. Nao compartilhe a URL nem o arquivo de estado.")
    end,
})
discordSection:AddToggle({
    Name = "Avisar quando obter o alvo", Default = state.webhookEnabled, Flag = "shared_discordEnabled",
    Callback = function(value)
        if not ready then return end
        state.webhookEnabled = value == true
        saveState()
    end,
})
discordSection:AddButton({
    Name = "Ver status dos avisos",
    Callback = function()
        notify("Diamond Store | Discord", (state.webhookEnabled and "Avisos ativados" or "Avisos desativados")
            .. " | Webhook: " .. (validWebhook(state.webhook) and "configurado" or "ausente/invalido")
            .. ". Apenas alvos obtidos em giros desta execucao geram aviso.", 7)
    end,
})

local configTab = Window:AddTab({ Name = "Configuracoes", Icon = "gear" })
local configSection = configTab:AddSection({ Name = "PREFERENCIAS", Position = "Center" })
configSection:AddButton({
    Name = "Salvar configuracao",
    Callback = function()
        local success = saveState()
        notify("Diamond Store", success and "Configuracoes das duas abas salvas." or "Seu executor nao conseguiu salvar o arquivo de configuracao.")
    end,
})
configSection:AddButton({
    Name = "Parar tudo",
    Callback = function()
        pendingResumeCancelled = true
        if activeRun then activeRun.cancelled = true end
        state.resumeMode = ""
        saveState()
        notify("Diamond Store", "Parada solicitada. Nenhum novo giro sera enviado.")
    end,
})
configSection:AddButton({
    Name = "Ajuda | Rapidez e rollback",
    Callback = function()
        notify("Diamond Store",
            "Giros sequenciais, sem esperar a animacao quando o resultado e confirmado. "
            .. "Para em qualquer um dos ate 4 alvos Secret, Ultra ou Evo selecionados; campos vazios sao ignorados. "
            .. "Nao troque o slot durante os giros. Rollback nao garante devolucao. "
            .. "Depois de reconectar, reexecute o script para retomar a aba salva.", 12)
    end,
})

-- Retoma somente uma rodada que chegou ao rollback; nao inicia apenas por haver alvo salvo.
local resume = state.resumeMode
state.resumeMode = ""
saveState()
task.delay(2, function()
    ready = true
    if modes[resume] then
        -- Se o jogador cancelou antes de terminar a inicializacao, nao retoma.
        if pendingResumeCancelled then return end
        startMode(modes[resume])
    else
        notify("Diamond Store", "Escolha Estilos ou Habilidades, confira o alvo e clique em Iniciar giros.", 6)
    end
end)
