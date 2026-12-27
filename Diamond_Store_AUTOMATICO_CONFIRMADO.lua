-- DIAMOND STORE | ModernV2 original | Preparacao automatica e confirmacao final
-- Nome em retorno/evento nao anuncia premio: exige consenso estavel da tela e do slot.
-- Quatro alvos por aba; quantidade 1-100; catalogo atualizavel sem recriar o painel.
-- Testes locais usam uma simulacao do Roblox; nao comprovam reversao de giros.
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
local UI_STABLE_TIME = 0.6
local NONE = "-- Nenhum --"
local ready = false
local busy = false
local activeRun
local pendingResumeCancelled = false
local Environment = getfenv()
local sharedEnvironment = Environment
if type(Environment.getgenv) == "function" then
    local ok, shared = pcall(Environment.getgenv)
    if ok and type(shared) == "table" then sharedEnvironment = shared end
end
local logFile = "DiamondStore_diagnostico_" .. tostring(LocalPlayer.UserId) .. ".txt"
local diagnostics = {}
local controller = { alive = true, connections = {}, dropdowns = {} }

local function record(message)
    local line = os.date("!%Y-%m-%d %H:%M:%S") .. " UTC | "
        .. tostring(message):gsub("https?://%S+", "[URL removida]"):sub(1, 600)
    table.insert(diagnostics, line)
    while #diagnostics > 100 do table.remove(diagnostics, 1) end
    print("[Diamond Store] " .. line)
    if type(writefile) == "function" then
        pcall(function() writefile(logFile, table.concat(diagnostics, "\n")) end)
    end
end

pcall(function()
    if type(isfile) == "function" and type(readfile) == "function" and isfile(logFile) then
        local previous = readfile(logFile)
        if type(previous) == "string" then
            for line in previous:sub(-24000):gmatch("[^\r\n]+") do table.insert(diagnostics, line) end
        end
    end
end)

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
    return { target = "", targets = { "", "", "", "" }, pendingTargets = { "", "", "", "" }, spinType = "Normal", limit = DEFAULT_LIMIT, rarity = "" }
end

-- Campos antigos de estilo e webhook continuam compativeis.
local state = defaults()
state.webhook = ""
state.webhookEnabled = false
state.ability = defaults()
state.lastMode = "style"
state.resumeMode = ""
state.autoStart = true

local function loadMode(destination, source)
    if type(source) ~= "table" then return end
    if type(source.targets) == "table" then
        for i = 1, 4 do
            destination.targets[i] = type(source.targets[i]) == "string" and trim(source.targets[i]) or ""
        end
    elseif type(source.target) == "string" then
        destination.targets[1] = trim(source.target)
    end
    if type(source.pendingTargets) == "table" then
        for i = 1, 4 do
            if type(source.pendingTargets[i]) == "string" then destination.pendingTargets[i] = trim(source.pendingTargets[i]) end
        end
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
    if type(data.autoStart) == "boolean" then state.autoStart = data.autoStart end
    if data.lastMode == "style" or data.lastMode == "ability" then state.lastMode = data.lastMode end
    if data.resumeMode == "style" or data.resumeMode == "ability" then state.resumeMode = data.resumeMode end
end)

local function saveState()
    if type(writefile) ~= "function" then return false end
    return pcall(function() writefile(STATE_FILE, HttpService:JSONEncode(state)) end)
end

local previous = sharedEnvironment.DiamondStoreController
if type(previous) == "table" then
    if type(previous.Stop) == "function" then pcall(previous.Stop, previous) end
    if type(previous.IsBusy) == "function" and previous:IsBusy() then
        warn("[Diamond Store] A copia anterior ainda aguarda uma resposta. Aguarde a parada e reexecute este arquivo.")
        return
    end
    if type(previous.Destroy) == "function" then pcall(previous.Destroy, previous) end
end

function controller:IsBusy() return busy end
function controller:Stop()
    pendingResumeCancelled = true
    self.autoMode = nil
    self.requestedMode = nil
    if activeRun then activeRun.cancelled = true end
    state.resumeMode = ""
    saveState()
end
function controller:Destroy()
    self:Stop()
    self.alive = false
    for _, control in ipairs(self.dropdowns) do
        if type(control.Close) == "function" then pcall(control.Close, control) end
    end
    for _, connection in ipairs(self.connections) do pcall(function() connection:Disconnect() end) end
    self.connections = {}
    if self.Window and type(self.Window.Destroy) == "function" then pcall(self.Window.Destroy, self.Window) end
end

-- Mesma familia ModernV2 do painel anterior. A fonte fica presa a uma revisao;
-- o endereco antigo so e usado como alternativa, sem trocar por outro layout.
local UI_SOURCES = {
    "https://raw.githubusercontent.com/nexiuse/NexHubNewUI/2e5158a86c4d8be164281acab65b5b5f1bb2320b/MainV2.lua",
    "https://robloxui.vercel.app/",
}
local function loadOriginalUI()
    for _, url in ipairs(UI_SOURCES) do
        local ok, library = pcall(function()
            local source = game:HttpGet(url)
            if type(source) ~= "string" or #source < 100 or source:match("^%s*<") then
                error("Resposta da biblioteca nao contem codigo Lua.")
            end
            local compiled, err = loadstring(source)
            if not compiled then error(err) end
            return compiled()
        end)
        if ok and type(library) == "table" and type(library.Window) == "function" then
            return library
        end
        record("Fonte do painel ModernV2 indisponivel; tentando alternativa da mesma biblioteca.")
    end
    return nil
end
local ModernV2 = loadOriginalUI()
if not ModernV2 then
    warn("[Diamond Store] Nao consegui carregar o painel original. Nenhum giro foi iniciado. Confira a conexao e reexecute.")
    return
end
local Window = ModernV2:Window({
    Title = "Diamond Store | Estilos e Habilidades",
    Content = "Volleyball Legends - Edicao Diamond",
    Color = Color3.fromRGB(0, 160, 255),
    Size = UDim2.fromOffset(590, 450),
    ShowUser = true,
    Search = true,
    ConfigEnabled = false,
    -- A persistencia e controlada abaixo, evitando que toggles salvos disparem giros.
    Config = { ConfigFolder = "DiamondStoreStylesAbilities", AutoSave = false, AutoLoad = false },
})
controller.Window = Window
sharedEnvironment.DiamondStoreController = controller
if type(Window.OnDestroy) == "function" then
    Window:OnDestroy(function()
        controller:Stop()
        controller.alive = false
        for _, control in ipairs(controller.dropdowns) do
            if type(control.Close) == "function" then pcall(control.Close, control) end
        end
        for _, connection in ipairs(controller.connections) do pcall(function() connection:Disconnect() end) end
        controller.connections = {}
    end)
end
record("Painel ModernV2 original carregado.")

local function notify(title, content, duration)
    pcall(function()
        Window:Notify({ Title = title, Content = content, Duration = duration or 4 })
    end)
end

local modes = {
    style = { key = "style", label = "Estilo", plural = "Estilos", panel = "Styles", service = "StyleService", settings = state },
    ability = { key = "ability", label = "Habilidade", plural = "Habilidades", panel = "Abilities", service = "AbilityService", settings = state.ability },
}

-- Versoes da mesma ModernV2 usam AddTextInput nas secoes e AddInput nas labels.
local function addInput(section, options)
    local add = section.AddTextInput or section.AddInput
    assert(type(add) == "function", "ModernV2 sem suporte a campo de texto.")
    return add(section, options)
end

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

local function getEquipped(mode)
    local panel = panelFor(mode)
    local slots = panel and panel:FindFirstChild("LeftSidePanel")
    if not slots then return nil, nil end
    for _, slot in ipairs(slots:GetChildren()) do
        local subheader = slot:FindFirstChild("Subheader")
        local title = slot:FindFirstChild("Title")
        if subheader and title and (subheader:IsA("TextLabel") or subheader:IsA("TextButton"))
            and (title:IsA("TextLabel") or title:IsA("TextButton")) then
            local status = norm(subheader.Text)
            if status == "equipped" or status == "equipado" then
                return trim(title.Text), slot.Name
            end
        end
    end
    return nil, nil
end

-- Le apenas o catalogo de probabilidades, nunca slots, anuncios ou modulos.
-- Funciona com Groups/Secret_Dropdown e com Normal/Secret e Lucky/Secret.
local function getCatalog(mode)
    local catalog = {}
    local panel = panelFor(mode)
    local rarities = panel and panel:FindFirstChild("RaritiesPanel")
    if not rarities then return catalog end
    local branch = rarities:FindFirstChild(mode.settings.spinType == "Lucky" and "Lucky" or "Normal")
    local root = branch or rarities:FindFirstChild("Groups") or rarities
    local allowed = { secret = "Secret", secrets = "Secret", secreto = "Secret", secretos = "Secret", ultra = "Ultra", evo = "Evo" }
    local function tierFromNode(node)
        local key = norm(node.Name):gsub("dropdown$", ""):gsub("group$", "")
        if allowed[key] then return allowed[key] end
        local title = node:FindFirstChild("Title")
        if title and (title:IsA("TextLabel") or title:IsA("TextButton")) then
            local text = trim((title.Text:gsub("<[^>]+>", "")))
            local word = text:match("^([%a]+)")
            if word then return allowed[word:lower()] end
        end
        return nil
    end
    for _, object in ipairs(root:GetDescendants()) do
        if object.Name == "DisplayName" and (object:IsA("TextLabel") or object:IsA("TextButton")) then
            local name = trim((object.Text:gsub("<[^>]+>", "")))
            local container = object.Parent
            local internal = container and container.Name or ""
            local tier
            local ancestor = container and container.Parent
            while ancestor and ancestor ~= rarities do
                tier = tierFromNode(ancestor)
                if tier then break end
                ancestor = ancestor.Parent
            end
            if name ~= "" and norm(name) ~= "name" and norm(internal) ~= "template" then
                local fallback = container and container.Parent
                local entry = { name = name, id = internal, rarity = tier or (fallback and fallback.Name or ""), selectable = tier ~= nil }
                catalog[norm(name)] = entry
                if internal ~= "" then catalog[norm(internal)] = entry end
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

local function sameResult(run, a, b)
    if same(a, b) then return true end
    local first, second = run.catalog[norm(a)], run.catalog[norm(b)]
    return first ~= nil and second ~= nil and same(first.id, second.id)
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
local function getRemote(serviceName, remoteName, timeout, isEvent)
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
                    local rf = service and service:FindFirstChild(isEvent and "RE" or "RF")
                    local remote = rf and rf:FindFirstChild(remoteName)
                    if remote and remote:IsA(isEvent and "RemoteEvent" or "RemoteFunction") then return remote end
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
        if run then
            local equipped = getEquipped(run.mode)
            if equipped and targetMatches(run, equipped) then return false end
        end
        return remote:InvokeServer("MouseButton1", true, "Spike\xE2\x80\x8B\x8F")
    end)
end

local function getRequestFunction()
    if type(request) == "function" then return request end
    if type(http_request) == "function" then return http_request end
    for _, key in ipairs({ "syn", "http", "fluxus" }) do
        local api = Environment[key] or sharedEnvironment[key]
        if type(api) == "table" and type(api.request) == "function" then return api.request end
    end
    return nil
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
    return nil
end

local function sendTargetToDiscord(run, obtained)
    -- Captura valores antes da tarefa assincrona; editar outra aba nao muda o aviso.
    if not state.webhookEnabled or not run.confirmedTarget or run.done < 1
        or not sameResult(run, run.confirmedTarget, obtained) then return end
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

-- Nomes vindos de retorno/evento sao candidatos, nunca comprovacao de entrega.
local function resultName(run, ...)
    local fields = run.mode.key == "ability"
        and { "Ability", "ability", "AbilityName", "abilityName", "Name", "name", "Result", "result", "Data", "data" }
        or { "Style", "style", "StyleName", "styleName", "Name", "name", "Result", "result", "Data", "data" }
    local names, seen, remaining = {}, {}, 64
    local sawTarget = false
    local function visit(value, depth)
        if depth > 5 or remaining <= 0 then return end
        remaining = remaining - 1
        if type(value) == "string" then
            local entry = run.catalog[norm(value)]
            if entry then
                names[norm(entry.id)] = entry.name
                if targetMatches(run, value) then sawTarget = true end
            end
        elseif type(value) == "table" and not seen[value] then
            seen[value] = true
            for _, key in ipairs(fields) do visit(value[key], depth + 1) end
            for i = 1, 4 do visit(value[i], depth + 1) end
        end
    end
    for i = 1, select("#", ...) do visit(select(i, ...), 0) end
    local count, only = 0, nil
    for _, name in pairs(names) do count = count + 1; only = name end
    return count == 1 and only or nil, sawTarget
end

-- Sem consenso entre a tela e o slot, nao anuncia sucesso e nao envia outro giro.
local function stableEquipped(run, before, hint, initial)
    local deadline = os.clock() + RESULT_TIMEOUT
    local candidate, since
    while true do
        if run.cancelled or not controller.alive then return "stopped" end
        local current = getCurrent(run.mode)
        local equipped, slot = getEquipped(run.mode)
        if run.slot and slot and run.slot ~= slot then
            return "error", "O slot equipado mudou. Giros parados para preservar a conta."
        end
        run.slot = run.slot or slot
        if run.eventResult then
            local eventName, eventTarget = resultName(run, table.unpack(run.eventResult, 1, run.eventResult.n))
            if eventTarget then run.suspectedTarget = true end
            if eventName then hint = eventName end
        end
        local coherent = current and equipped and slot and sameResult(run, current, equipped)
            and run.catalog[norm(equipped)] ~= nil
        if coherent then
            local changed = before and not sameResult(run, equipped, before)
            local repeatConfirmed = hint and sameResult(run, hint, equipped) and not run.suspectedTarget
            local canConfirm = initial or changed or repeatConfirmed
            if not initial and targetMatches(run, equipped) and hint and not sameResult(run, hint, equipped) then
                canConfirm = false -- fontes em conflito: para de pedir giros, sem anunciar um premio
            end
            if canConfirm then
                if not sameResult(run, candidate, equipped) then candidate, since = equipped, os.clock() end
                if os.clock() - since >= UI_STABLE_TIME then
                    local entry = run.catalog[norm(equipped)]
                    local name = entry and entry.name or equipped
                    if initial then return "initial", name end
                    if targetMatches(run, name) then
                        run.confirmedTarget = name
                        return "found", name
                    end
                    return "confirmed", name
                end
            else candidate, since = nil, nil end
        else candidate, since = nil, nil end
        if os.clock() >= deadline then
            record(run.mode.plural .. ": sem consenso final entre tela e slot; nenhum sucesso foi anunciado.")
            return "uncertain", "Resultado nao confirmado na tela e no slot equipado. Parei sem novo giro nem rollback. Confira o jogo."
        end
        RunService.Heartbeat:Wait()
    end
end

local function runRolls(run)
    local roll = getRemote(run.mode.service, "Roll", 8)
    if not roll then return "error", run.mode.service .. "/Roll nao encontrado." end
    if run.cancelled then return "stopped" end
    local initialStatus, initialName = stableEquipped(run, nil, nil, true)
    if initialStatus ~= "initial" then return initialStatus, initialName end
    if targetMatches(run, initialName) then return "already", initialName end
    local event = getRemote(run.mode.service, "PlayRollCutscene", 0, true)
    if event then
        run.eventConnection = event.OnClientEvent:Connect(function(...)
            if not run.cancelled and run.pending then
                run.eventResult = table.pack(...)
                local _, possibleTarget = resultName(run, ...)
                if possibleTarget then run.suspectedTarget = true end
            end
        end)
    end
    local last = initialName
    for index = 1, run.limit do
        if run.cancelled then return "stopped" end
        run.pending = true
        run.eventResult = nil
        run.suspectedTarget = false
        local reply
        local delays = { 0.35, 0.8, 1.6 }
        for attempt = 1, 4 do
            if run.cancelled then return "stopped" end
            local equipped, slot = getEquipped(run.mode)
            if run.slot and slot and run.slot ~= slot then return "error", "O slot equipado mudou. Giros parados." end
            -- Mudanca fora de um pedido confirmado: nao considera que foi um premio.
            if equipped and not sameResult(run, equipped, last) then
                return "uncertain", "O resultado mudou fora do giro esperado. Parei sem anunciar sucesso; confira o slot."
            end
            local waiting = true
            task.delay(12, function()
                if waiting and controller.alive then notify("Diamond Store", "Servidor ainda sem resposta ao giro; nenhum novo pedido sera enviado.", 8) end
            end)
            reply = table.pack(pcall(function() return roll:InvokeServer(run.spinType == "Lucky") end))
            waiting = false
            if run.cancelled then return "stopped" end
            if not reply[1] then return "error", "Falha na chamada de giro. Confira o resultado no jogo antes de reiniciar." end
            if reply[2] ~= false then break end
            record(run.mode.plural .. ": pedido recusado, tentativa " .. attempt .. ".")
            local _, possible = resultName(run, table.unpack(reply, 2, reply.n))
            if possible or run.suspectedTarget then
                return "uncertain", "Pedido recusado com indicacao de alvo. Parei para conferir; nao anunciei que foi obtido."
            end
            if not delays[attempt] then break end
            local untilTime = os.clock() + delays[attempt]
            repeat
                if run.cancelled then return "stopped" end
                local now, nowSlot = getEquipped(run.mode)
                if (run.slot and nowSlot and run.slot ~= nowSlot) or (now and not sameResult(run, now, last)) then
                    return "uncertain", "Slot ou resultado mudou durante a espera. Parei sem novo giro nem anuncio."
                end
                RunService.Heartbeat:Wait()
            until os.clock() >= untilTime
        end
        if reply[2] == false then return "rejected", "Servidor recusou o giro apos as tentativas. Confira saldo e bloqueio do slot." end
        run.done = run.done + 1
        local hint, possible = resultName(run, table.unpack(reply, 2, reply.n))
        if possible then run.suspectedTarget = true end
        record(run.mode.plural .. ": pedido " .. run.done .. "/" .. run.limit .. "; aguardando confirmacao no slot e na tela.")
        local status, name = stableEquipped(run, last, hint, false)
        run.pending = false
        if status ~= "confirmed" then return status, name end
        last = name
    end
    return "limit", run.done
end

local function stopMode(mode, reset)
    if not ready or controller.preparing then pendingResumeCancelled = true end
    controller.autoMode = nil
    controller.requestedMode = nil
    if activeRun and activeRun.mode == mode then activeRun.cancelled = true end
    if state.resumeMode == mode.key then state.resumeMode = "" end
    if reset then
        mode.settings.target = ""
        mode.settings.targets = { "", "", "", "" }
        mode.settings.spinType = "Normal"
        mode.settings.limit = DEFAULT_LIMIT
        mode.settings.rarity = ""
        mode.pendingTargets = { "", "", "", "" }
        mode.settings.pendingTargets = mode.pendingTargets
        mode.limitValid = true
        mode.uiUpdating = true
        local ok, err = pcall(function()
            for _, control in ipairs(mode.controls or {}) do control:SetValue(NONE) end
            if mode.spinControl then mode.spinControl:SetValue("Normal") end
            if mode.limitControl then mode.limitControl:SetValue(tostring(DEFAULT_LIMIT)) end
            if mode.rarityControl then mode.rarityControl:SetValue("") end
        end)
        mode.uiUpdating = false
        if not ok then record("Falha ao redefinir um controle: " .. tostring(err)) end
        if mode.refreshCatalog then mode.refreshCatalog(true) end
    end
    saveState()
    notify("Diamond Store | " .. mode.plural, reset
        and "Parado e alvo redefinido. Webhook preservado."
        or "Parada solicitada. Um giro ja enviado pode terminar; nao havera novo giro nem rollback.")
end

-- Aciona somente os botoes normais do lobby para o jogo montar seus catalogos.
-- Nao executa modulos e nao faz giros durante a preparacao.
local function catalogCount(mode)
    local seen, count = {}, 0
    for _, entry in pairs(getCatalog(mode)) do
        if entry.selectable and not seen[norm(entry.id)] then seen[norm(entry.id)] = true; count = count + 1 end
    end
    return count
end

local function activateGameButton(button, preferred)
    if not button then return false end
    local getConnections = Environment.getconnections or sharedEnvironment.getconnections
    local fireSignal = Environment.firesignal or sharedEnvironment.firesignal
    local signals = preferred and { preferred } or { "Activated", "MouseButton1Click" }
    for _, signalName in ipairs(signals) do
        local okSignal, signal = pcall(function() return button[signalName] end)
        if okSignal and signal then
            if type(getConnections) == "function" then
                local ok, connections = pcall(getConnections, signal)
                if ok and type(connections) == "table" then
                    local fired = false
                    for _, connection in ipairs(connections) do
                        if connection.Enabled ~= false then
                            if type(connection.Fire) == "function" then
                                if pcall(connection.Fire, connection) then fired = true end
                            elseif type(connection.Function) == "function" then
                                if pcall(connection.Function) then fired = true end
                            end
                        end
                    end
                    if fired then return true end
                end
            elseif type(fireSignal) == "function" then
                return pcall(fireSignal, signal)
            end
        end
    end
    if not preferred then
        local ok, vim = pcall(function() return game:GetService("VirtualInputManager") end)
        if ok and vim then
            return pcall(function()
                local x = button.AbsolutePosition.X + button.AbsoluteSize.X / 2
                local y = button.AbsolutePosition.Y + button.AbsoluteSize.Y / 2
                local screen = button:FindFirstAncestorWhichIsA("ScreenGui")
                if screen and not screen.IgnoreGuiInset then
                    local inset = game:GetService("GuiService"):GetGuiInset()
                    x, y = x + inset.X, y + inset.Y
                end
                vim:SendMouseButtonEvent(x, y, 0, true, game, 0)
                task.wait(0.05)
                vim:SendMouseButtonEvent(x, y, 0, false, game, 0)
            end)
        end
    end
    return false
end

local function prepareGamePanel(mode, needOpen)
    local panel = panelFor(mode)
    if catalogCount(mode) > 0 and (not needOpen or (panel and panel.Visible == true)) then return true end
    if busy and (not activeRun or activeRun.mode ~= mode) then return false end
    if not controller.alive or pendingResumeCancelled then return false end
    -- Volta ao lobby pelo botao real caso outra tela esteja aberta.
    for _, key in ipairs({ "style", "ability" }) do
        local other = modes[key]
        local otherPanel = panelFor(other)
        if other ~= mode and otherPanel and otherPanel.Visible == true then
            local bottom = otherPanel:FindFirstChild("BottomPanel")
            activateGameButton(bottom and bottom:FindFirstChild("BackBtn"))
            task.wait(0.1)
        end
    end
    local gui = LocalPlayer:FindFirstChild("PlayerGui")
    local interface = gui and gui:FindFirstChild("Interface")
    local lobby = interface and interface:FindFirstChild("Lobby")
    local buttons = lobby and lobby:FindFirstChild("Buttons")
    local button = buttons and buttons:FindFirstChild(mode.panel)
    if not button then
        record(mode.plural .. ": botao do lobby ainda indisponivel; preparacao sera repetida automaticamente.")
        return false
    end
    for _, signalName in ipairs({ "Activated", "MouseButton1Click", "virtual" }) do
        if not controller.alive or pendingResumeCancelled or (activeRun and activeRun.cancelled) then return false end
        local fired = activateGameButton(button, signalName ~= "virtual" and signalName or nil)
        if fired then
            local deadline = os.clock() + 2.5
            repeat
                if not controller.alive or pendingResumeCancelled or (activeRun and activeRun.cancelled) then return false end
                panel = panelFor(mode)
                if catalogCount(mode) > 0 and (not needOpen or (panel and panel.Visible == true)) then
                    if mode.refreshCatalog then mode.refreshCatalog(false) end
                    record(mode.plural .. ": tela preparada automaticamente pelo botao do jogo.")
                    return true
                end
                RunService.Heartbeat:Wait()
            until os.clock() >= deadline
        end
    end
    record(mode.plural .. ": o executor nao conseguiu preparar a tela nesta tentativa.")
    return false
end

local function startMode(mode)
    if not ready or not controller.alive then return end
    if controller.preparing then
        controller.requestedMode = mode.key
        notify("Diamond Store", "Preparando as telas do jogo automaticamente. Vou iniciar esta aba quando os dados estiverem prontos.", 6)
        return
    end
    if busy then
        notify("Diamond Store", "Ja existe uma operacao em andamento. Pare e aguarde a conclusao antes de iniciar outra aba.")
        return
    end
    pendingResumeCancelled = false
    local settings = mode.settings
    if mode.limitValid == false then
        notify("Diamond Store", "A quantidade digitada e invalida. Digite um inteiro de 1 a 100 antes de iniciar.", 6)
        return
    end
    if mode.refreshCatalog then mode.refreshCatalog(false) end
    if selectedText(settings) == "nenhum" then
        notify("Diamond Store | " .. mode.plural, "Informe o alvo antes de iniciar.")
        return
    end
    local catalog = getCatalog(mode)
    local targetSet, selected = {}, {}
    for i = 1, 4 do
        local name = trim(settings.targets[i])
        if name ~= "" then
            local entry = catalog[norm(name)]
            if not entry or not entry.selectable then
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
        local taskOk, taskError = pcall(function()
            local ok, status, info = pcall(function()
                if not prepareGamePanel(mode, true) then
                    return "error", "Nao consegui preparar a tela automaticamente. Copie o diagnostico; nenhum giro foi enviado."
                end
                return runRolls(run)
            end)
            run.pending = false
            if run.eventConnection then pcall(function() run.eventConnection:Disconnect() end); run.eventConnection = nil end
            if not ok then
                status, info = "error", "Erro ao ler os dados do jogo. Abra novamente a tela e tente iniciar."
            end
            if run.cancelled then status = "stopped" end
            if status == "found" and not run.confirmedTarget then
                status, info = "uncertain", "Indicacao de alvo sem confirmacao final. Nenhum sucesso foi anunciado."
            end
            record(mode.plural .. ": parada " .. tostring(status) .. ", pedidos aceitos " .. run.done .. ". " .. tostring(info or ""))

            if status == "found" then
                local entry = run.catalog[norm(info)]
                local name = entry and entry.name or info
                notify("Diamond Store | Alvo obtido!", tostring(name), 6)
                sendTargetToDiscord(run, name)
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
        end)
        run.pending = false
        if run.eventConnection then pcall(function() run.eventConnection:Disconnect() end) end
        if not taskOk then
            record("Falha no encerramento da rodada: " .. tostring(taskError))
            notify("Diamond Store", "Operacao interrompida por erro. Painel liberado; copie o diagnostico em Configuracoes.", 8)
        end
        if run.cancelled or not taskOk then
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
    mode.pendingTargets = {}
    mode.controls = {}
    mode.limitValid = true
    for i = 1, 4 do
        mode.pendingTargets[i] = settings.targets[i] ~= "" and settings.targets[i] or (settings.pendingTargets[i] or "")
        settings.targets[i] = ""
    end
    settings.pendingTargets = mode.pendingTargets
    settings.target = ""
    local catalog, optionMap, optionLabels = {}, {}, {}
    local cachedValues, signature = { NONE }, nil
    local updating = false

    local function refreshCatalog(force)
        if updating or not controller.alive then return #cachedValues - 1 end
        catalog = getCatalog(mode)
        local entries, seen = {}, {}
        for _, entry in pairs(catalog) do
            if entry.selectable and not seen[norm(entry.id)] then
                seen[norm(entry.id)] = true
                table.insert(entries, entry)
            end
        end
        table.sort(entries, function(a, b)
            if a.rarity ~= b.rarity then return a.rarity < b.rarity end
            return a.name:lower() < b.name:lower()
        end)
        local values, maps, labels = { NONE }, {}, {}
        for _, entry in ipairs(entries) do
            local label = entry.name .. " [" .. entry.rarity .. "]"
            table.insert(values, label)
            maps[label] = entry
            labels[norm(entry.id)] = label
        end
        local newSignature = table.concat(values, "\n")
        local changed = signature ~= newSignature
        optionMap, optionLabels, cachedValues = maps, labels, values
        updating = true
        local stateChanged = false
        local ok, err = pcall(function()
            for i = 1, 4 do
                local raw = settings.targets[i] ~= "" and settings.targets[i] or mode.pendingTargets[i]
                local entry = raw and catalog[norm(raw)]
                local label = NONE
                if entry and entry.selectable then
                    label = optionLabels[norm(entry.id)]
                    if settings.targets[i] ~= entry.name then stateChanged = true end
                    settings.targets[i] = entry.name
                    mode.pendingTargets[i] = ""
                elseif raw and raw ~= "" then
                    if settings.targets[i] ~= "" then stateChanged = true end
                    mode.pendingTargets[i] = raw
                    settings.targets[i] = ""
                end
                local control = mode.controls[i]
                if control then
                    if force or changed then control:SetValues(values) end
                    if force or changed or control:GetValue() ~= label then control:SetValue(label) end
                end
            end
        end)
        updating = false
        if not ok then error("Falha ao atualizar os seletores ModernV2: " .. tostring(err)) end
        signature = newSignature
        settings.target = settings.targets[1]
        if stateChanged then saveState() end
        return #entries
    end
    mode.refreshCatalog = refreshCatalog
    refreshCatalog(false)

    for index = 1, 4 do
        local slot = index
        local entry = catalog[norm(settings.targets[slot])]
        local initial = entry and optionLabels[norm(entry.id)] or NONE
        local control = section:AddDropdown({
            Name = "Alvo " .. slot .. (slot > 1 and " (opcional)" or ""),
            Values = cachedValues, Default = initial, Flag = mode.key .. "_target_" .. slot,
            Size = 170, Search = true, Multi = false, AutoUpdate = false,
            DropdownPosition = "Center", AutoSelectFirst = false,
            Callback = function(value)
                if not ready or updating or mode.uiUpdating or not controller.alive then return end
                if value == nil or value == NONE then
                    settings.targets[slot] = ""
                    mode.pendingTargets[slot] = ""
                else
                    local found = optionMap[tostring(value)]
                    if not found then return end
                    local fresh = getCatalog(mode)[norm(found.id)]
                    if not fresh or not fresh.selectable then
                        refreshCatalog(true)
                        notify("Diamond Store", "A opcao mudou no catalogo. Atualizei a lista; escolha novamente.")
                        return
                    end
                    settings.targets[slot] = fresh.name
                    mode.pendingTargets[slot] = ""
                end
                settings.target = settings.targets[1]
                state.lastMode = mode.key
                saveState()
            end,
        })
        assert(control and type(control.SetValues) == "function" and type(control.SetValue) == "function"
            and type(control.GetValue) == "function", "A biblioteca ModernV2 nao oferece os metodos de seletor esperados.")
        table.insert(mode.controls, control)
        table.insert(controller.dropdowns, control)
        if control.OpenSignal and type(control.OpenSignal.Connect) == "function" then
            table.insert(controller.connections, control.OpenSignal:Connect(function(open)
                if open and controller.alive then refreshCatalog(false) end
            end))
        end
    end
    section:AddButton({
        Name = "Atualizar lista (Secret / Ultra / Evo)",
        Callback = function()
            local count = refreshCatalog(true)
            record(mode.plural .. ": " .. count .. " opcoes atualizadas nos quatro seletores.")
            notify("Diamond Store | " .. mode.plural, count > 0
                and (count .. " opcoes carregadas. Clique em um dos quatro campos Alvo.")
                or ("Abra a tela de " .. mode.plural .. " no jogo e atualize novamente. Nenhum alvo foi selecionado automaticamente."), 8)
        end,
    })
    mode.spinControl = section:AddDropdown({
        Name = "Tipo de giro", Values = { "Normal", "Lucky" },
        Default = settings.spinType, Flag = mode.key .. "_spinType",
        Callback = function(value)
            if not ready or updating or mode.uiUpdating or (value ~= "Normal" and value ~= "Lucky") then return end
            settings.spinType = value
            state.lastMode = mode.key
            refreshCatalog(true)
            saveState()
        end,
    })
    table.insert(controller.dropdowns, mode.spinControl)
    mode.limitControl = addInput(section, {
        Name = "Quantidade de giros (1 a 100)", Placeholder = "Inteiro de 1 a 100",
        Default = tostring(settings.limit), Flag = mode.key .. "_limit_input", Size = 150,
        Callback = function(value)
            if not ready or mode.uiUpdating then return end
            local text = trim(value)
            local number = tonumber(text)
            mode.limitValid = text:match("^%d+$") ~= nil and number ~= nil and number >= 1 and number <= 100
            if mode.limitValid then
                settings.limit = number
                saveState()
            end
        end,
    })
    mode.rarityControl = addInput(section, {
        Name = "Raridade do alvo (opcional)", Placeholder = "Vazio = buscar no catalogo do jogo",
        Default = settings.rarity, Flag = mode.key .. "_rarity",
        Callback = function(value)
            if not ready or mode.uiUpdating then return end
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
            if not ready or not controller.alive or busy then
                notify("Diamond Store", "Aguarde a operacao atual terminar.")
                return
            end
            local manual = { mode = mode, catalog = getCatalog(mode), targetSet = {}, cancelled = false }
            for i = 1, 4 do
                local name = trim(mode.settings.targets[i])
                if name ~= "" then
                    manual.targetSet[norm(name)] = true
                    local entry = manual.catalog[norm(name)]
                    if entry then manual.targetSet[norm(entry.id)] = true end
                end
            end
            busy = true
            activeRun = manual
            task.spawn(function()
                local ok, err = pcall(function()
                    local success, response = dataRollback(manual)
                    if not manual.cancelled then
                        record("Rollback manual: " .. ((success and response ~= false) and "chamada concluida; devolucao nao verificada" or "chamada falhou, foi recusada ou foi bloqueada para preservar um alvo"))
                        notify("Diamond Store | Rollback", success and response ~= false
                            and "Chamada concluida. Isso nao confirma devolucao de giros."
                            or "Chamada falhou, foi recusada ou foi bloqueada para preservar um alvo.", 7)
                    end
                end)
                if not ok then record("Falha no rollback manual: " .. tostring(err)) end
                activeRun = nil
                busy = false
            end)
        end,
    })
end

buildModeTab(modes.style)
buildModeTab(modes.ability)

local discordTab = Window:AddTab({ Name = "Discord", Icon = "bell" })
local discordSection = discordTab:AddSection({ Name = "AVISOS DE ESTILOS E HABILIDADES", Position = "Center" })
addInput(discordSection, {
    Name = "URL do webhook", Placeholder = "https://discord.com/api/webhooks/...", Default = state.webhook,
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
    Name = "Copiar diagnostico",
    Callback = function()
        local report = table.concat(diagnostics, "\n")
        print(report)
        local clipboard = Environment.setclipboard or sharedEnvironment.setclipboard
        local copied = type(clipboard) == "function" and pcall(clipboard, report)
        notify("Diamond Store", copied and "Diagnostico copiado. Cole na conversa." or "Diagnostico registrado no console e salvo quando permitido.", 6)
    end,
})
configSection:AddToggle({
    Name = "Iniciar automaticamente ao executar",
    Default = state.autoStart,
    Callback = function(value)
        if not ready then return end
        state.autoStart = value == true
        if not state.autoStart then
            controller.autoMode = nil
            controller.requestedMode = nil
        end
        saveState()
    end,
})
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
        controller.autoMode = nil
        controller.requestedMode = nil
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

local resume = state.resumeMode
state.resumeMode = ""
local hadSavedSelection = {}
for _, key in ipairs({ "style", "ability" }) do
    local mode = modes[key]
    for i = 1, 4 do
        if mode.settings.targets[i] ~= "" or (mode.pendingTargets[i] and mode.pendingTargets[i] ~= "") then hadSavedSelection[key] = true end
    end
end
if state.autoStart then
    controller.autoMode = modes[resume] and resume or (hadSavedSelection[state.lastMode] and state.lastMode or nil)
end
saveState()

local function maybeAutoStart()
    if not ready or not controller.alive or controller.preparing or busy or pendingResumeCancelled then return end
    local wanted = controller.requestedMode or controller.autoMode
    local mode = modes[wanted]
    if mode then
        mode.refreshCatalog(false)
        if selectedText(mode.settings) ~= "nenhum" then
            controller.requestedMode, controller.autoMode = nil, nil
            record(mode.plural .. ": iniciando a ultima aba salva automaticamente.")
            startMode(mode)
        end
    end
end

local function bootstrapCatalogs()
    if controller.preparing or busy or not controller.alive or pendingResumeCancelled then return end
    controller.preparing = true
    local ok, err = pcall(function()
        for _, key in ipairs({ "style", "ability" }) do
            if not controller.alive or pendingResumeCancelled then break end
            local mode = modes[key]
            prepareGamePanel(mode, false)
            mode.refreshCatalog(false)
        end
    end)
    controller.preparing = false
    if not ok then record("Falha na preparacao automatica: " .. tostring(err)) end
    maybeAutoStart()
end

local catalogElapsed, lastPreparation = 0, -100
local refreshSignal = RunService.Heartbeat:Connect(function(dt)
    if not controller.alive then return end
    catalogElapsed = catalogElapsed + (tonumber(dt) or 0)
    if catalogElapsed < 1 then return end
    catalogElapsed = 0
    local missing = false
    for _, key in ipairs({ "style", "ability" }) do
        local mode = modes[key]
        local ok, count = pcall(mode.refreshCatalog, false)
        if not ok and not mode.refreshError then
            mode.refreshError = true
            record(mode.plural .. ": " .. tostring(count))
        elseif ok then
            mode.refreshError = false
            if count == 0 then missing = true end
        end
    end
    if ready and missing and not busy and not controller.preparing and not pendingResumeCancelled
        and os.clock() - lastPreparation >= 5 then
        lastPreparation = os.clock()
        task.spawn(bootstrapCatalogs)
    end
    maybeAutoStart()
end)
table.insert(controller.connections, refreshSignal)

task.delay(2, function()
    if not controller.alive then return end
    ready = true
    lastPreparation = os.clock()
    bootstrapCatalogs()
    notify("Diamond Store", "Catalogos atualizados automaticamente. Escolha ate quatro alvos; com alvos salvos, a ultima aba pode iniciar sozinha conforme a opcao em Configuracoes.", 9)
end)
