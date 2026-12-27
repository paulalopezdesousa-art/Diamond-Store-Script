-- DIAMOND_STORE_ENGINE single-mode-v8
-- Compatibilidade de retomada: DIAMOND_STORE_ENGINE single-mode-v7; DIAMOND_STORE_ENGINE single-mode-v6; DIAMOND_STORE_ENGINE single-mode-v5; DIAMOND_STORE_ENGINE single-mode-v4; DIAMOND_STORE_ENGINE single-mode-v3; DIAMOND_STORE_ENGINE single-mode-v2.
-- DIAMOND STORE | Fluxo direto nos resultados claros; confirmacao de alvo e saldo preservada.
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

local LEGACY_STATE_FILE = "DiamondStore_AutoStyle_state.json"
local STATE_FILE = "DiamondStore_AutoStyle_state_" .. tostring(LocalPlayer.UserId) .. "_" .. tostring(game.PlaceId) .. ".json"
local BALANCE_WAIT = 12
local BALANCE_STABLE_TIME = 1
local DEFAULT_LIMIT = 10
local RESULT_TIMEOUT = 10
local SELF_URL = "https://raw.githubusercontent.com/paulalopezdesousa-art/Diamond-Store-Script/main/Diamond_Store_AUTOMATICO_CONFIRMADO.lua"
-- O carregador pode fornecer a URL da revisao exata. Essa mesma revisao
-- sera reutilizada no relogin, sem depender da propagacao do cache de main.
local suppliedUrl = ...
local pinnedSource = false
if type(suppliedUrl) == "string" then
    local revision = suppliedUrl:match("^https://raw%.githubusercontent%.com/paulalopezdesousa%-art/Diamond%-Store%-Script/([0-9a-f]+)/Diamond_Store_AUTOMATICO_CONFIRMADO%.lua$")
    if revision and #revision == 40 then SELF_URL, pinnedSource = suppliedUrl, true end
end
local UI_STABLE_TIME = 0.6
local SLOT_MISMATCH_TIME = 1.2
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
local controller = { version = "single-mode-v8", alive = true, loading = true, connections = {}, dropdowns = {} }

local logDirty, logScheduled = false, false
local function flushDiagnostics()
    if logDirty and type(writefile) == "function" then
        local ok = pcall(function() writefile(logFile, table.concat(diagnostics, "\n")) end)
        if ok then logDirty = false end
    end
end

local function record(message)
    local line = os.date("!%Y-%m-%d %H:%M:%S") .. " UTC | "
        .. tostring(message):gsub("https?://%S+", "[URL removida]"):sub(1, 600)
    table.insert(diagnostics, line)
    while #diagnostics > 100 do table.remove(diagnostics, 1) end
    print("[Diamond Store] " .. line)
    logDirty = true
    if not logScheduled then
        logScheduled = true
        task.delay(1, function()
            logScheduled = false
            flushDiagnostics()
        end)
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

local function usableName(value)
    local key = norm(value)
    return key ~= "" and key ~= "name" and key ~= "loading" and key ~= "locked" and key ~= "none"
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
state.resumeFlow = nil
state.paused = false
state.pendingBatch = nil
state.userId = LocalPlayer.UserId
state.placeId = game.PlaceId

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

local function loadFlow(source)
    if type(source) ~= "table" or (source.mode ~= "style" and source.mode ~= "ability") then return nil end
    if source.userId and source.userId ~= LocalPlayer.UserId then return nil end
    if source.placeId and source.placeId ~= game.PlaceId then return nil end
    if source.reason ~= "rollback" and source.reason ~= "verify" and source.reason ~= "refund_failed" then return nil end
    local flow = {
        mode = source.mode, reason = source.reason,
        userId = LocalPlayer.UserId, placeId = game.PlaceId,
        beforeName = type(source.beforeName) == "string" and source.beforeName or "",
        slot = type(source.slot) == "string" and source.slot or nil,
        batchDone = math.clamp(math.floor(tonumber(source.batchDone) or 0), 0, 100),
        pending = source.pending == true,
        recoveries = math.clamp(math.floor(tonumber(source.recoveries) or 0), 0, 3),
    }
    if type(source.config) == "table" then
        flow.config = defaults()
        loadMode(flow.config, source.config)
    end
    for _, key in ipairs({ "baseline", "after" }) do
        local resource = source[key]
        if type(resource) == "table" and (resource.kind == "lucky" or resource.kind == "normal" or resource.kind == "yen")
            and type(resource.amount) == "number" and resource.amount >= 0 and resource.amount < 1e12 then
            flow[key] = { kind = resource.kind, amount = resource.amount }
            if type(resource.yen) == "number" and resource.yen >= 0 and resource.yen < 1e12 then flow[key].yen = resource.yen end
        end
    end
    return flow
end

pcall(function()
    if type(isfile) ~= "function" or type(readfile) ~= "function" then return end
    local path = isfile(STATE_FILE) and STATE_FILE or (isfile(LEGACY_STATE_FILE) and LEGACY_STATE_FILE or nil)
    if not path then return end
    local data = HttpService:JSONDecode(readfile(path))
    if type(data) ~= "table" then return end
    loadMode(state, data)
    loadMode(state.ability, data.ability)
    if type(data.webhook) == "string" then state.webhook = trim(data.webhook) end
    if type(data.webhookEnabled) == "boolean" then state.webhookEnabled = data.webhookEnabled end
    local sameAccount = (not data.userId or data.userId == LocalPlayer.UserId)
        and (not data.placeId or data.placeId == game.PlaceId)
    if sameAccount then
        state.paused = data.paused == true
        state.resumeFlow = loadFlow(data.resumeFlow)
        state.pendingBatch = loadFlow(data.pendingBatch)
        if not state.pendingBatch and state.resumeFlow and (state.resumeFlow.batchDone > 0 or state.resumeFlow.pending
            or state.resumeFlow.reason == "rollback" or state.resumeFlow.reason == "refund_failed") then
            state.pendingBatch = loadFlow(state.resumeFlow)
        end
    end
    if type(data.autoStart) == "boolean" then state.autoStart = sameAccount and data.autoStart end
    if data.lastMode == "style" or data.lastMode == "ability" then state.lastMode = data.lastMode end
    if sameAccount and (data.resumeMode == "style" or data.resumeMode == "ability") then state.resumeMode = data.resumeMode end
end)

-- Migra a pausa antiga causada exclusivamente pela verificacao de devolucao.
if state.resumeFlow and state.resumeFlow.reason == "refund_failed" then
    state.resumeFlow.reason = "rollback"
    state.resumeMode = state.resumeFlow.mode
    state.paused = false
end

local savedBatch = state.pendingBatch or state.resumeFlow
if savedBatch and savedBatch.config and not state.paused then
    loadMode(savedBatch.mode == "ability" and state.ability or state, savedBatch.config)
end

local function saveState()
    if type(writefile) ~= "function" or type(readfile) ~= "function" or type(isfile) ~= "function" then return false end
    local ok, response = pcall(function() return writefile(STATE_FILE, HttpService:JSONEncode(state)) end)
    return ok and response ~= false
end

local previous = sharedEnvironment.DiamondStoreController
if type(previous) == "table" then
    if previous.alive and previous.version == controller.version then
        print("[Diamond Store] Esta versao ja esta ativa; mantendo a rodada e o painel existentes.")
        return
    end
    if type(previous.Stop) == "function" then pcall(previous.Stop, previous) end
    if type(previous.IsBusy) == "function" and previous:IsBusy() then
        warn("[Diamond Store] A copia anterior ainda aguarda uma resposta. Aguarde a parada e reexecute este arquivo.")
        return
    end
    if type(previous.Destroy) == "function" then pcall(previous.Destroy, previous) end
end

function controller:IsBusy() return self.loading == true or busy or self.rejoining == true or (self.inFlight or 0) > 0 end
function controller:Stop()
    pendingResumeCancelled = true
    self.autoMode = nil
    self.requestedMode = nil
    if activeRun then activeRun.cancelled = true end
    if self.rejoinRun then self.rejoinRun.cancelled = true end
    self.rejoining = false
    for _, mode in pairs(self.modes or {}) do
        if mode.setAutoState then mode.setAutoState(false) end
    end
    flushDiagnostics()
    state.paused = true
    state.resumeMode = ""
    state.resumeFlow = nil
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

-- Reserva a execucao antes da requisicao HTTP, que pode ceder a outra copia.
sharedEnvironment.DiamondStoreController = controller
local function abandonStartup()
    controller.loading, controller.alive = false, false
    if sharedEnvironment.DiamondStoreController == controller then sharedEnvironment.DiamondStoreController = nil end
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
    abandonStartup()
    warn("[Diamond Store] Nao consegui carregar o painel original. Nenhum giro foi iniciado. Confira a conexao e reexecute.")
    return
end
local windowOk, Window = pcall(function() return ModernV2:Window({
    Title = "Diamond Store | Estilos e Habilidades",
    Content = "Volleyball Legends - Edicao Diamond",
    Color = Color3.fromRGB(0, 160, 255),
    Size = UDim2.fromOffset(590, 450),
    ShowUser = true,
    Search = true,
    ConfigEnabled = false,
    -- A persistencia e controlada abaixo, evitando que toggles salvos disparem giros.
    Config = { ConfigFolder = "DiamondStoreStylesAbilities", AutoSave = false, AutoLoad = false },
}) end)
if not windowOk or type(Window) ~= "table" then
    abandonStartup()
    warn("[Diamond Store] Falha ao criar o painel. Nenhum giro enviado; reexecute quando a interface estiver disponivel.")
    return
end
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
controller.modes = modes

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
        if usableName(value) then return value end
    end
    return nil
end

local function getEquipped(mode)
    local panel = panelFor(mode)
    local slots = panel and panel:FindFirstChild("LeftSidePanel")
    if not slots then return nil, nil end
    local found, foundSlot
    for _, slot in ipairs(slots:GetChildren()) do
        local subheader = slot:FindFirstChild("Subheader")
        local title = slot:FindFirstChild("Title")
        if slot.Name:match("^Slot%d+$") and subheader and title
            and (subheader:IsA("TextLabel") or subheader:IsA("TextButton"))
            and (title:IsA("TextLabel") or title:IsA("TextButton")) then
            local status = norm(subheader.Text)
            if status == "equipped" or status == "equipado" then
                if not usableName(title.Text) then return nil, nil end
                if foundSlot then return nil, nil end
                found, foundSlot = trim(title.Text), slot.Name
            end
        end
    end
    return found, foundSlot
end

local function textOf(object)
    if object and (object:IsA("TextLabel") or object:IsA("TextButton")) then return trim(object.Text) end
    return ""
end

local function amountIn(value)
    local digits = tostring(value or ""):gsub("[,%.%s]", "")
    if not digits:match("^%d+$") then return nil end
    local amount = tonumber(digits)
    return amount and amount < 1e12 and amount or nil
end

-- Preco ("1 Spin = 250") nao e quantidade de giros.
local function readResource(mode, spinType, preferred)
    local panel = panelFor(mode)
    local bottom = panel and panel:FindFirstChild("BottomPanel")
    if not bottom then return nil end
    local yenButton = bottom:FindFirstChild("YenAmountButton")
    local yen = amountIn(textOf(yenButton and yenButton:FindFirstChild("Amount")))
    if spinType == "Lucky" then
        local list = bottom:FindFirstChild("LuckyList")
        local button = list and list:FindFirstChild("LuckySpinBtn")
        if not button then return nil end
        for _, object in ipairs({ button, button:FindFirstChild("Text") or button, button:FindFirstChild("Title") or button }) do
            local value = textOf(object):lower():match("lucky%s+spins%s*[-:]?%s*(%d[%d,%.%s]*)")
            local amount = value and amountIn(value)
            if amount then return { kind = "lucky", amount = amount } end
        end
        return nil
    end
    local text = textOf(bottom:FindFirstChild("SpinsLeft")):lower()
    local value = text:match("spins%s+left%s*[-:]?%s*(%d[%d,%.%s]*)")
    local normal = value and amountIn(value)
    if normal == nil and text:match("1%s+spin%s*=") then normal = 0 end
    if preferred == "yen" or (preferred ~= "normal" and (not normal or normal == 0) and yen) then
        return yen and { kind = "yen", amount = yen } or nil
    end
    if normal then return { kind = "normal", amount = normal, yen = yen } end
    return yen and { kind = "yen", amount = yen } or nil
end

local function resourceSpent(before, after)
    return before and after and before.kind == after.kind
        and (after.amount < before.amount or (before.yen and after.yen and after.yen < before.yen))
end

local function resourceRestored(before, after)
    return before and after and before.kind == after.kind and after.amount >= before.amount
        and (not before.yen or (after.yen and after.yen >= before.yen))
end

-- O saldo original fica fixo ate a devolucao completa ou a entrega de um alvo.
local function checkpoint(run, reason, persist)
    local oldFlow, oldBatch, oldResume = state.resumeFlow, state.pendingBatch, state.resumeMode
    local baseline = oldBatch and oldBatch.mode == run.mode.key and oldBatch.baseline or run.baseline
    local flow = {
        mode = run.mode.key, reason = reason, beforeName = run.beforeName or "", slot = run.slot,
        userId = LocalPlayer.UserId, placeId = game.PlaceId,
        batchDone = run.done, pending = run.unconfirmed == true, recoveries = run.recoveries or 0,
        baseline = baseline,
        after = readResource(run.mode, run.spinType, baseline and baseline.kind),
        config = { targets = run.targets, spinType = run.spinType, limit = run.limit, rarity = run.rarity },
    }
    if oldBatch and oldBatch.mode ~= run.mode.key then return false end
    state.resumeMode, state.resumeFlow = run.mode.key, flow
    if run.done > 0 or run.unconfirmed or reason == "rollback" then
        state.pendingBatch = loadFlow(flow)
    else state.pendingBatch = nil end
    if persist == false or saveState() then return true end
    state.resumeFlow, state.pendingBatch, state.resumeMode = oldFlow, oldBatch, oldResume
    return false
end

local function completeBalance(value)
    return value ~= nil and (value.kind ~= "normal" or value.yen ~= nil)
end

local function sameBalance(a, b)
    return a and b and a.kind == b.kind and a.amount == b.amount and a.yen == b.yen
end

local function availableBalance(value)
    return completeBalance(value) and (value.amount > 0 or (value.kind == "normal" and value.yen > 0))
end

local function balanceText(value)
    if not value then return "indisponivel" end
    return value.kind .. "=" .. tostring(value.amount) .. (value.yen and (", yen=" .. tostring(value.yen)) or "")
end

local function waitBalance(run, expected)
    local deadline, candidate, since = os.clock() + BALANCE_WAIT, nil, nil
    repeat
        if run.cancelled or not controller.alive then return "stopped" end
        local actual = readResource(run.mode, run.spinType, expected and expected.kind)
        local eligible = expected and completeBalance(actual) and resourceRestored(expected, actual)
            or (not expected and availableBalance(actual))
        if eligible then
            if not sameBalance(candidate, actual) then candidate, since = actual, os.clock() end
            local stableFor = expected and (2 * BALANCE_STABLE_TIME) or BALANCE_STABLE_TIME
            if os.clock() - since >= stableFor then return "ready", actual end
        else candidate, since = nil, nil end
        RunService.Heartbeat:Wait()
    until os.clock() >= deadline
    record(run.mode.plural .. ": saldo aguardado " .. balanceText(expected) .. "; leitura "
        .. balanceText(readResource(run.mode, run.spinType, expected and expected.kind)) .. ". Nenhum novo lote enviado.")
    return "waiting"
end

-- Le apenas o catalogo de probabilidades, nunca slots, anuncios ou modulos.
-- Funciona com Groups/Secret_Dropdown e com Normal/Secret e Lucky/Secret.
local function getCatalog(mode, spinType)
    local catalog = {}
    local panel = panelFor(mode)
    local rarities = panel and panel:FindFirstChild("RaritiesPanel")
    if not rarities then return catalog end
    -- Reconhecimento inclui os dois tipos: um comum equipado pode nao existir no Lucky.
    -- Apenas a disponibilidade de selecao e filtrada pelo tipo escolhido.
    local root = rarities:FindFirstChild("Groups") or rarities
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
            local tier, profile
            local ancestor = container and container.Parent
            while ancestor and ancestor ~= rarities do
                tier = tier or tierFromNode(ancestor)
                if ancestor.Name == "Normal" or ancestor.Name == "Lucky" then profile = ancestor.Name end
                ancestor = ancestor.Parent
            end
            if usableName(name) and norm(internal) ~= "template" then
                local fallback = container and container.Parent
                local active = profile == nil or profile == (spinType or mode.settings.spinType)
                local entry = catalog[norm(internal)] or { name = name, id = internal, rarity = tier or (fallback and fallback.Name or ""), selectable = false }
                entry.selectable = entry.selectable or (tier ~= nil and active)
                if active then entry.name = name; entry.rarity = tier or entry.rarity end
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
    local remote = getRemote("SettingsService", "UpdateKeybind", 5)
    if not remote or (run and run.cancelled) then return false, false end
    if run and getCurrent(run.mode) and targetMatches(run, getCurrent(run.mode)) then return false, false end
    if run then
        local equipped = getEquipped(run.mode)
        if equipped and targetMatches(run, equipped) then return false, false end
    end
    local reply
    controller.inFlight = (controller.inFlight or 0) + 1
    task.spawn(function()
        local response = table.pack(pcall(function() return remote:InvokeServer("MouseButton1", true, "Spike\xE2\x80\x8B\x8F") end))
        controller.inFlight = math.max(0, (controller.inFlight or 0) - 1)
        if controller.alive and not (run and run.cancelled) then reply = response end
    end)
    local deadline = os.clock() + 8
    while not reply and controller.alive and not (run and run.cancelled) and os.clock() < deadline do RunService.Heartbeat:Wait() end
    if not reply then return false, false end
    return reply[1], reply[2]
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

-- Espera somente quando a leitura do slot falta ou diverge. O caso normal e direto.
local function readRunSlot(run, timeout)
    local deadline = os.clock() + math.max(0, timeout or RESULT_TIMEOUT)
    local differentSlot, since
    repeat
        if run.cancelled or not controller.alive then return "stopped" end
        local equipped, slot = getEquipped(run.mode)
        local current = getCurrent(run.mode)
        if current and equipped and slot and sameResult(run, current, equipped) then
            if not run.slot or slot == run.slot then return "ready", equipped, slot end
            if differentSlot ~= slot then differentSlot, since = slot, os.clock() end
            if os.clock() - since >= SLOT_MISMATCH_TIME then
                run.hardStop = true
                local message = "A tela confirmou outro slot equipado (" .. tostring(run.slot)
                    .. " -> " .. tostring(slot) .. "). Giros interrompidos."
                record(run.mode.plural .. ": " .. message)
                return "error", message
            end
        else differentSlot, since = nil, nil end
        if os.clock() >= deadline then
            return "uncertain", "Leitura do slot ainda instavel. Atualizando sem enviar outro giro."
        end
        RunService.Heartbeat:Wait()
    until false
end

-- Sem consenso entre a tela e o slot, nao anuncia sucesso e nao envia outro giro.
local function stableEquipped(run, before, hint, initial)
    local deadline = os.clock() + RESULT_TIMEOUT
    local candidate, candidateSlot, since
    -- Apos rollback o saldo ainda precisa ser conferido; o slot salvo nao e
    -- uma selecao atual da nova sessao. So sera substituido apos a devolucao.
    local refundSelection = initial and run.flow
        and (run.flow.reason == "rollback" or run.flow.reason == "refund_failed")
    while true do
        if run.cancelled or not controller.alive then return "stopped" end
        local current = getCurrent(run.mode)
        local equipped, slot = getEquipped(run.mode)
        if run.slot and not refundSelection and slot ~= run.slot then
            local status, value, actualSlot = readRunSlot(run, deadline - os.clock())
            if status ~= "ready" then return status, value end
            equipped, slot, current = value, actualSlot, getCurrent(run.mode)
            candidate, candidateSlot, since = nil, nil, nil
        end
        if not initial and (targetMatches(run, current) or targetMatches(run, equipped)) then run.suspectedTarget = true end
        if run.eventResult then
            local eventName, eventTarget = resultName(run, table.unpack(run.eventResult, 1, run.eventResult.n))
            if eventTarget then run.suspectedTarget = true end
            if eventName then hint = eventName end
        end
        local coherent = current and equipped and slot and sameResult(run, current, equipped)
        if coherent then
            local changed = before and not sameResult(run, equipped, before)
            local spent = not initial and resourceSpent(run.requestResource,
                readResource(run.mode, run.spinType, run.requestResource and run.requestResource.kind))
            -- Sem nome no retorno/evento, espera o prazo de leitura para nao ultrapassar uma entrega atrasada.
            local repeatFromBalance = spent and os.clock() - (run.resultAt or os.clock()) >= RESULT_TIMEOUT - UI_STABLE_TIME - 0.2
            local repeatConfirmed = not run.suspectedTarget
                and ((hint and sameResult(run, hint, equipped)) or (not hint and repeatFromBalance))
            local canConfirm = initial or changed or repeatConfirmed
            if not initial and targetMatches(run, equipped) and hint and not sameResult(run, hint, equipped) then
                canConfirm = false -- fontes em conflito: para de pedir giros, sem anunciar um premio
            end
            if canConfirm then
                -- Caminho direto apenas com resultado claro e estado correspondente.
                local clearNonTarget = not initial and not run.suspectedTarget and hint
                    and not targetMatches(run, equipped) and sameResult(run, hint, equipped)
                    and (changed or (run.directResult and spent))
                if clearNonTarget then
                    local entry = run.catalog[norm(equipped)]
                    return "confirmed", entry and entry.name or equipped
                end
                if candidateSlot ~= slot or not sameResult(run, candidate, equipped) then
                    candidate, candidateSlot, since = equipped, slot, os.clock()
                end
                local stability = initial and run.flow and run.flow.reason == "verify" and run.flow.pending
                    and not targetMatches(run, equipped) and 1.5 or UI_STABLE_TIME
                if os.clock() - since >= stability then
                    local entry = run.catalog[norm(equipped)]
                    local name = entry and entry.name or equipped
                    if initial then
                        if not refundSelection then run.slot = slot end
                        return "initial", name, slot
                    end
                    if targetMatches(run, name) then
                        run.confirmedTarget = name
                        return "found", name
                    end
                    return "confirmed", name
                end
            else candidate, candidateSlot, since = nil, nil, nil end
        else candidate, candidateSlot, since = nil, nil, nil end
        if os.clock() >= deadline then
            record(run.mode.plural .. ": sem consenso final entre tela e slot; nenhum sucesso foi anunciado.")
            return "uncertain", "Resultado ainda sem consenso entre tela e slot. Vou reconectar para atualizar a leitura sem sobrescrever um possivel alvo."
        end
        RunService.Heartbeat:Wait()
    end
end

local function invokeRoll(run, remote)
    if run.cancelled or not controller.alive then return nil, "stopped" end
    local reply, completed
    controller.inFlight = (controller.inFlight or 0) + 1
    task.spawn(function()
        if run.cancelled or not controller.alive then
            controller.inFlight = math.max(0, (controller.inFlight or 0) - 1)
            return
        end
        local response = table.pack(pcall(function() return remote:InvokeServer(run.spinType == "Lucky") end))
        controller.inFlight = math.max(0, (controller.inFlight or 0) - 1)
        if not run.cancelled and controller.alive then reply, completed = response, true end
    end)
    local deadline = os.clock() + 12
    while not completed and not run.cancelled and controller.alive and os.clock() < deadline do
        RunService.Heartbeat:Wait()
    end
    if run.cancelled or not controller.alive then return nil, "stopped" end
    if not completed then return nil, "uncertain" end
    return reply
end

local function runRolls(run)
    if run.cancelled then return "stopped" end
    local initialStatus, initialName, initialSlot = stableEquipped(run, nil, nil, true)
    if initialStatus ~= "initial" then return initialStatus, initialName end
    run.beforeName = initialName
    local refundSlotChanged = run.flow and (run.flow.reason == "rollback" or run.flow.reason == "refund_failed")
        and run.slot ~= initialSlot
    if targetMatches(run, initialName) and not refundSlotChanged then
        if run.flow and run.flow.reason == "verify" and run.flow.pending and run.flow.batchDone > 0
            and not targetMatches(run, run.flow.beforeName) then
            run.done = math.max(run.done, run.flow.batchDone)
            run.confirmedTarget = initialName
            return "found", initialName
        end
        return "already", initialName
    end
    if state.pendingBatch and not run.baseline then
        return "refund_wait", "Referencia do lote pendente ausente; mantendo a recuperacao sem novos giros."
    end
    if run.flow and (run.flow.reason == "rollback" or run.flow.reason == "refund_failed") then
        if not run.baseline then
            record(run.mode.plural .. ": referencia de saldo ausente no lote pendente; nenhum novo giro sera enviado.")
            return "refund_wait", "Referencia do lote anterior indisponivel; recuperacao em andamento sem novos giros."
        end
        notify("Diamond Store", "Conferindo a devolucao do lote anterior. A retomada sera automatica quando o saldo original voltar.", 8)
        local status, balance = waitBalance(run, run.baseline)
        if status == "stopped" then return "stopped" end
        if status ~= "ready" then return "refund_wait", "A devolucao completa ainda nao foi confirmada. Continuando a recuperacao automaticamente." end
        local equipped, slot = getEquipped(run.mode)
        if slot ~= initialSlot or not sameResult(run, equipped, initialName)
            or not sameResult(run, getCurrent(run.mode), equipped) then
            local selectionStatus, name, actualSlot = stableEquipped(run, nil, nil, true)
            if selectionStatus ~= "initial" then return selectionStatus, name end
            initialName, initialSlot = name, actualSlot
        end
        local oldBatch, oldFlow = state.pendingBatch, state.resumeFlow
        state.pendingBatch, state.resumeFlow = nil, nil
        if not saveState() then
            state.pendingBatch, state.resumeFlow = oldBatch, oldFlow
            run.hardStop = true
            return "error", "Nao consegui salvar a confirmacao do saldo; nenhum novo lote enviado."
        end
        run.done, run.recoveries, run.flow, run.baseline = 0, 0, nil, balance
        run.slot, run.beforeName = initialSlot, initialName
        record(run.mode.plural .. ": devolucao completa observada. Saldo " .. balanceText(balance) .. "; novo lote liberado.")
        if targetMatches(run, initialName) then return "already", initialName end
    end
    if not state.pendingBatch and run.flow then run.baseline = nil end
    if not run.baseline then
        local status, balance = waitBalance(run)
        if status == "stopped" then return "stopped" end
        if status ~= "ready" then return "balance_wait", "Saldo ainda indisponivel; atualizando a leitura automaticamente sem gastar." end
        run.baseline = balance
    end
    if run.targetsValid == false then
        run.hardStop = true
        return "error", "Saldo recuperado, mas um alvo antigo saiu do catalogo. Selecione um alvo disponivel."
    end
    local roll = getRemote(run.mode.service, "Roll", 8)
    if not roll then return "error", run.mode.service .. "/Roll nao encontrado." end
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
    local last, rejectedRounds = initialName, 0
    while run.done < run.limit do
        if run.cancelled then return "stopped" end
        run.pending = true
        run.eventResult = nil
        run.suspectedTarget = false
        run.directResult = false
        local reply
        local delays = { 0.35, 0.8, 1.6 }
        for attempt = 1, 4 do
            if run.cancelled then return "stopped" end
            local slotStatus, equipped = readRunSlot(run)
            if slotStatus ~= "ready" then return slotStatus, equipped end
            -- Mudanca fora de um pedido confirmado: nao considera que foi um premio.
            if equipped and not sameResult(run, equipped, last) then
                return "uncertain", "O resultado mudou fora do giro esperado. Parei sem anunciar sucesso; confira o slot."
            end
            run.requestResource = readResource(run.mode, run.spinType, run.baseline and run.baseline.kind)
            if not availableBalance(run.requestResource) then
                return run.done > 0 and "rejected" or "balance_wait", "Saldo ainda insuficiente ou ilegivel; nenhum novo pedido enviado."
            end
            run.requestAt = os.clock()
            run.unconfirmed = true
            run.done = run.done + 1
            if not checkpoint(run, "verify") then
                run.done = run.done - 1
                run.unconfirmed, run.hardStop = false, true
                return "error", "Nao consegui registrar o saldo antes do giro. Nenhum pedido foi enviado."
            end
            local callStatus
            reply, callStatus = invokeRoll(run, roll)
            if run.cancelled then return "stopped" end
            if not reply then return callStatus or "uncertain", "Servidor sem resposta ao giro; reconectando para verificar o resultado." end
            if not reply[1] then return "uncertain", "Falha na resposta de giro; reconectando para verificar antes de gastar novamente." end
            run.resultAt = os.clock()
            if reply[2] ~= false then break end
            record(run.mode.plural .. ": pedido recusado, tentativa " .. attempt .. ".")
            local _, possible = resultName(run, table.unpack(reply, 2, reply.n))
            if possible or run.suspectedTarget then
                return "uncertain", "Pedido recusado com indicacao de alvo. Parei para conferir; nao anunciei que foi obtido."
            end
            if resourceSpent(run.requestResource, readResource(run.mode, run.spinType, run.requestResource and run.requestResource.kind)) then
                return "uncertain", "Saldo mudou apesar da resposta de recusa; verificando em outra conexao."
            end
            run.done = run.done - 1
            run.unconfirmed = false
            if not checkpoint(run, "verify") then
                run.hardStop = true
                return "error", "Nao consegui registrar a recusa do giro; pedidos interrompidos."
            end
            if not delays[attempt] then break end
            local untilTime = os.clock() + delays[attempt]
            repeat
                if run.cancelled then return "stopped" end
                local slotStatus, now = readRunSlot(run)
                if slotStatus ~= "ready" then return slotStatus, now end
                if now and not sameResult(run, now, last) then
                    return "uncertain", "Slot ou resultado mudou durante a espera. Parei sem novo giro nem anuncio."
                end
                RunService.Heartbeat:Wait()
            until os.clock() >= untilTime
        end
        if reply[2] == false then
            if run.done > 0 then return "rejected", "Servidor recusou novos giros; reconectando para retomar outro lote." end
            rejectedRounds = rejectedRounds + 1
            if rejectedRounds >= 3 then return "resync", "Servidor ainda recusa o giro; atualizando a conexao automaticamente." end
            local delay = math.min(10, 2 ^ rejectedRounds)
            notify("Diamond Store", "Servidor recusou o giro. Tentando novamente automaticamente em " .. delay .. "s.", 5)
            local deadline = os.clock() + delay
            repeat
                if run.cancelled or not controller.alive then return "stopped" end
                local slotStatus, now = readRunSlot(run)
                if slotStatus ~= "ready" then return slotStatus, now end
                if now and not sameResult(run, now, last) then
                    return "uncertain", "O slot mudou durante a espera; verificando antes do proximo pedido."
                end
                RunService.Heartbeat:Wait()
            until os.clock() >= deadline
        else
            rejectedRounds = 0
            local hint, possible = resultName(run, table.unpack(reply, 2, reply.n))
            if possible then run.suspectedTarget = true end
            if hint and not possible then
                for i = 2, reply.n do
                    if type(reply[i]) == "string" and sameResult(run, reply[i], hint) then run.directResult = true end
                end
            end
            record(run.mode.plural .. ": pedido " .. run.done .. "/" .. run.limit .. "; aguardando confirmacao no slot e na tela.")
            local status, name = stableEquipped(run, last, hint, false)
            run.pending = false
            if status ~= "confirmed" then return status, name end
            last = name
            run.beforeName = name
            run.unconfirmed = false
            run.recoveries = 0
            -- A reserva anterior ja protege este pedido no disco. Atualiza o resultado
            -- em memoria; o proximo pedido ou o fim do lote grava o novo estado.
            checkpoint(run, "verify", false)
        end
    end
    return "limit", run.done
end

local function stopMode(mode, reset)
    local working = activeRun or (controller.rejoining and controller.rejoinRun)
    if working and working.mode ~= mode then
        notify("Diamond Store", "A operacao ativa esta em " .. working.mode.plural .. ". Use Parar tudo para interrompe-la.")
        return
    end
    if not ready or controller.preparing then pendingResumeCancelled = true end
    controller.autoMode = nil
    controller.requestedMode = nil
    if controller.rejoinRun and controller.rejoinRun.mode == mode then controller.rejoinRun.cancelled = true; controller.rejoining = false end
    if state.resumeFlow and state.resumeFlow.mode == mode.key then state.resumeFlow = nil end
    state.paused = true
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
    flushDiagnostics()
    if mode.setAutoState then mode.setAutoState(false) end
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
    if not controller.alive or pendingResumeCancelled or controller.rejoining then return false end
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

local function queueResume()
    local queue = Environment.queue_on_teleport or sharedEnvironment.queue_on_teleport
        or Environment.queueonteleport or sharedEnvironment.queueonteleport
    if type(queue) ~= "function" then
        local api = Environment.syn or sharedEnvironment.syn
        if type(api) == "table" then queue = api.queue_on_teleport end
    end
    if type(queue) ~= "function" then
        record("Retomada: executor sem queue_on_teleport; o arquivo precisa estar no AutoExec.")
        return false
    end
    local resumeUrl = SELF_URL
    if not pinnedSource then resumeUrl = resumeUrl .. "?diamond_version=" .. controller.version .. "&t=" .. tostring(os.time()) end
    local loader = 'local ok,err=pcall(function() local s=game:HttpGet("' .. resumeUrl .. '"); '
        .. 'assert(type(s)=="string" and s:find("DIAMOND_STORE_ENGINE single-mode-v8",1,true),'
        .. '"Atualize o arquivo Diamond_Store_AUTOMATICO_CONFIRMADO.lua no GitHub para esta versao."); '
        .. 'local f,e=loadstring(s); assert(f,e); f("' .. resumeUrl .. '") end); if not ok then warn("[Diamond Store] Retomada: "..tostring(err)) end'
    local ok, response = pcall(queue, loader)
    ok = ok and response ~= false
    record(ok and "Retomada automatica registrada para a proxima conexao." or "Executor recusou o registro da retomada; usando AutoExec se configurado.")
    return ok
end

local function pauseRun(message)
    state.paused = true
    state.resumeMode = ""
    controller.autoMode, controller.requestedMode = nil, nil
    saveState()
    notify("Diamond Store", message, 9)
end

local function beginRejoin(run, reason)
    if run.cancelled or not controller.alive then return false end
    if reason == "verify" or run.waitingRefund then
        run.recoveries = math.min((run.recoveries or 0) + 1, 3)
    end
    if not checkpoint(run, reason) then
        pauseRun("O executor nao salvou a retomada. Giros parados; confira as funcoes de arquivo do executor.")
        return false
    end
    controller.rejoining = true
    controller.rejoinRun = run
    controller.autoMode, controller.requestedMode, controller.catalogRequested = nil, nil, nil
    local queued = queueResume()
    notify("Diamond Store", (reason == "verify" and "Atualizando a leitura em outra conexao. " or "Reconectando para retomar os giros. ")
        .. (queued and "A retomada foi agendada." or "A retomada depende do script no AutoExec do executor."), 8)

    local attempts, retryPending = 0, false
    local attemptTeleport
    local function failed(message)
        if not controller.rejoining or run.cancelled or not controller.alive or retryPending then return end
        record("Reconexao: tentativa " .. attempts .. " falhou. " .. tostring(message or ""))
        if attempts == 3 then notify("Diamond Store", "Reconexao ainda indisponivel; novas tentativas serao feitas automaticamente.", 8) end
        retryPending = true
        task.delay(math.min(30, 1.5 * attempts), function()
            retryPending = false
            if controller.rejoining and not run.cancelled and controller.alive then attemptTeleport() end
        end)
    end
    if TeleportService.TeleportInitFailed then
        local connection = TeleportService.TeleportInitFailed:Connect(function(player, _, message, placeId)
            if player == LocalPlayer and (not placeId or placeId == game.PlaceId) then failed(message) end
        end)
        table.insert(controller.connections, connection)
    end
    attemptTeleport = function()
        if not controller.rejoining or run.cancelled or not controller.alive then return end
        attempts = attempts + 1
        local ok, err = pcall(function() TeleportService:Teleport(game.PlaceId, LocalPlayer) end)
        if not ok then failed(err) end
    end
    local rejoinDelay = run.waitingRefund and math.min(30, 5 * 2 ^ (run.recoveries or 1))
        or (reason == "verify" and math.min(15, 2 ^ (run.recoveries or 1)) or 0.2)
    flushDiagnostics()
    task.delay(rejoinDelay, attemptTeleport)
    return true
end

local function startMode(mode, automatic)
    if not ready or not controller.alive then return end
    if controller.preparing then
        controller.requestedMode = mode.key
        notify("Diamond Store", "Preparando a aba escolhida. Vou iniciar quando os dados estiverem prontos.", 6)
        return
    end
    if busy or controller.rejoining or (controller.inFlight or 0) > 0 then
        notify("Diamond Store", "Ja existe uma operacao em andamento. Pare e aguarde a conclusao antes de iniciar outra aba.")
        return
    end
    pendingResumeCancelled = false
    local guarded = state.pendingBatch
    if guarded and guarded.mode ~= mode.key then
        notify("Diamond Store", "Existe um lote pendente em " .. (guarded.mode == "style" and "Estilos" or "Habilidades")
            .. ". Retome essa aba para concluir a recuperacao antes de iniciar outra.", 8)
        return
    end
    local settings = guarded and guarded.config or mode.settings
    if mode.limitValid == false and not guarded then
        notify("Diamond Store", "A quantidade digitada e invalida. Digite um inteiro de 1 a 100 antes de iniciar.", 6)
        return
    end
    if mode.refreshCatalog then mode.refreshCatalog(false) end
    if selectedText(settings) == "nenhum" then
        notify("Diamond Store | " .. mode.plural, "Informe o alvo antes de iniciar.")
        return
    end
    local catalog = getCatalog(mode, settings.spinType)
    local targetSet, selected, targetsValid = {}, {}, true
    for i = 1, 4 do
        local name = trim(settings.targets[i])
        if name ~= "" then
            local entry = catalog[norm(name)]
            if (not entry or not entry.selectable) and guarded then
                targetsValid = false
                entry = entry or { id = name, name = name }
            elseif not entry or not entry.selectable then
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
        flow = guarded or (automatic and state.resumeFlow and state.resumeFlow.mode == mode.key and state.resumeFlow or nil),
        rarity = settings.rarity, targetsValid = targetsValid,
        catalog = catalog, cancelled = false,
    }
    if run.flow then
        run.done = run.flow.reason == "verify" and run.flow.batchDone or 0
        run.slot = run.flow.slot
        run.baseline = run.flow.baseline
        run.recoveries = run.flow.recoveries
    end
    -- Alvo, tipo e limite ficam fixos durante a rodada; mudancas valem na proxima.
    state.paused = false
    if not automatic then state.resumeFlow = nil; state.resumeMode = "" end
    busy = true
    activeRun = run
    if mode.setAutoState then mode.setAutoState(true) end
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
            record(mode.plural .. ": resultado " .. tostring(status) .. ", pedidos do lote " .. run.done .. ". " .. tostring(info or ""))

            if status == "found" then
                state.resumeMode, state.resumeFlow, state.pendingBatch = "", nil, nil
                state.paused = true
                saveState()
                local entry = run.catalog[norm(info)]
                local name = entry and entry.name or info
                notify("Diamond Store | Alvo obtido!", tostring(name), 6)
                sendTargetToDiscord(run, name)
            elseif status == "already" then
                state.resumeMode, state.resumeFlow, state.pendingBatch = "", nil, nil
                state.paused = true
                saveState()
                notify("Diamond Store", "O alvo ja estava equipado. Nenhum giro ou webhook enviado.", 5)
            elseif status == "limit" or (status == "rejected" and run.done > 0) then
                if not checkpoint(run, "rollback") then
                    pauseRun("Nao consegui salvar a retomada. Nenhuma reconexao foi iniciada.")
                else
                    notify("Diamond Store | " .. mode.plural, "Lote sem alvo. Tentando rollback e reconexao; outro lote so sera liberado apos a devolucao completa.", 6)
                    local success, response = dataRollback(run)
                    if not run.cancelled then
                        if success and response ~= false then beginRejoin(run, "rollback")
                        else
                            record("Rollback sem confirmacao; reconectando para tentar retomar mesmo assim.")
                            beginRejoin(run, "rollback")
                        end
                    end
                end
            elseif status == "refund_wait" then
                run.waitingRefund = true
                if run.baseline then
                    local success, response = dataRollback(run)
                    record("Nova tentativa de recuperacao: " .. ((success and response ~= false) and "chamada concluida; saldo pendente" or "chamada indisponivel; saldo pendente"))
                end
                if not run.cancelled then beginRejoin(run, "rollback") end
            elseif status == "balance_wait" or status == "refund_failed" or status == "resync" then
                beginRejoin(run, "verify")
            elseif (status == "uncertain" or status == "error") and not run.hardStop then
                beginRejoin(run, "verify")
            elseif status ~= "stopped" then
                pauseRun(tostring(info or "Operacao interrompida."))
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
            state.resumeFlow = nil
            state.paused = true
            saveState()
        end
        activeRun = nil
        busy = false
        if not controller.rejoining and mode.setAutoState then mode.setAutoState(false) end
        flushDiagnostics()
    end)
end

local function buildModeTab(mode)
    local tab = Window:AddTab({ Name = mode.plural, Icon = "crosshairs", Type = "Double" })
    if tab.Signal and type(tab.Signal.Connect) == "function" then
        table.insert(controller.connections, tab.Signal:Connect(function(selected)
            if selected and ready and not busy and not controller.rejoining then
                controller.catalogRequested = mode.key
            end
        end))
    end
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
        if stateChanged and ready then saveState() end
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
                if open and controller.alive then
                    local count = refreshCatalog(false)
                    if count == 0 and not busy and not controller.rejoining then controller.catalogRequested = mode.key end
                end
            end))
        end
    end
    section:AddButton({
        Name = "Atualizar lista (Secret / Ultra / Evo)",
        Callback = function()
            local count = refreshCatalog(true)
            if count == 0 and not busy and not controller.rejoining then controller.catalogRequested = mode.key end
            record(mode.plural .. ": " .. count .. " opcoes atualizadas nos quatro seletores.")
            notify("Diamond Store | " .. mode.plural, count > 0
                and (count .. " opcoes carregadas. Clique em um dos quatro campos Alvo.")
                or ("Preparacao da aba solicitada; a lista sera preenchida assim que o jogo carregar os nomes."), 8)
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
    mode.autoControl = section:AddToggle({
        Name = "Girar automaticamente", Default = false, Flag = mode.key .. "_auto_loop",
        Callback = function(value)
            if not ready or mode.uiUpdating or not controller.alive then return end
            if value == true then startMode(mode) else stopMode(mode, false) end
            local running = (busy and activeRun and activeRun.mode == mode)
                or (controller.rejoining and controller.rejoinRun and controller.rejoinRun.mode == mode)
                or controller.requestedMode == mode.key
            mode.setAutoState(running == true)
        end,
    })
    mode.setAutoState = function(value)
        local previousUpdating = mode.uiUpdating
        mode.uiUpdating = true
        pcall(function() mode.autoControl:SetValue(value == true) end)
        mode.uiUpdating = previousUpdating
    end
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
            if not ready or not controller.alive or busy or controller.rejoining or (controller.inFlight or 0) > 0 then
                notify("Diamond Store", "Aguarde a operacao atual terminar.")
                return
            end
            if state.pendingBatch and state.pendingBatch.mode ~= mode.key then
                notify("Diamond Store", "Existe uma recuperacao pendente na outra aba. Conclua essa recuperacao antes de executar outro rollback.")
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
                    if state.pendingBatch then
                        local flow = state.pendingBatch
                        manual.done, manual.baseline, manual.slot = flow.batchDone, flow.baseline, flow.slot
                        manual.beforeName, manual.unconfirmed, manual.recoveries = flow.beforeName, flow.pending, flow.recoveries
                        local config = flow.config or mode.settings
                        manual.targets, manual.spinType, manual.limit, manual.rarity = config.targets, config.spinType, config.limit, config.rarity
                        for _, name in ipairs(config.targets) do
                            if name ~= "" then
                                manual.targetSet[norm(name)] = true
                                local entry = manual.catalog[norm(name)]
                                if entry then manual.targetSet[norm(entry.id)] = true end
                            end
                        end
                        if not checkpoint(manual, "rollback") then
                            notify("Diamond Store", "Nao consegui salvar a recuperacao pendente; nenhum rollback enviado.")
                            return
                        end
                    end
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
local webhookControl = addInput(discordSection, {
    Name = "URL do webhook", Placeholder = "https://discord.com/api/webhooks/...", Default = state.webhook,
    Flag = "shared_webhook",
    Callback = function(value)
        if not ready then return end
        state.webhook = trim(value)
        saveState()
        notify("Diamond Store | Discord", "Webhook salvo. Nao compartilhe a URL nem o arquivo de estado.")
    end,
})
local webhookToggle = discordSection:AddToggle({
    Name = "Avisar quando obter o alvo", Default = state.webhookEnabled, Flag = "shared_discordEnabled",
    Callback = function(value)
        if not ready then return end
        state.webhookEnabled = value == true
        saveState()
    end,
})
discordSection:AddButton({
    Name = "Testar webhook agora", Icon = "send",
    Callback = function()
        local url, requestFn = trim(state.webhook), getRequestFunction()
        if not validWebhook(url) then notify("Diamond Store | Discord", "Confira a URL do webhook antes do teste."); return end
        if not requestFn then notify("Diamond Store | Discord", "Seu executor nao suporta HTTP POST."); return end
        task.spawn(function()
            local ok, response = pcall(function()
                return requestFn({
                    Url = url, Method = "POST", Headers = { ["Content-Type"] = "application/json" },
                    Body = HttpService:JSONEncode({
                        username = "Diamond Store", allowed_mentions = { parse = {} },
                        embeds = {{ title = "💎 DIAMOND STORE | TESTE DE WEBHOOK",
                            description = "Teste manual de conexao. Nenhum giro foi realizado.", color = 0x009DFF,
                            fields = {{ name = "Conta Roblox", value = tostring(LocalPlayer.DisplayName) .. " (@" .. tostring(LocalPlayer.Name) .. ")" }},
                            timestamp = os.date("!%Y-%m-%dT%H:%M:%SZ") }},
                    }),
                })
            end)
            local code = ok and type(response) == "table" and tonumber(response.StatusCode or response.Status or response.status)
            notify("Diamond Store | Discord", code and code >= 200 and code < 300
                and "Teste recebido pelo Discord!" or "Falha no teste. Confira o webhook e a rede.", 6)
        end)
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

local diagnosticTab = Window:AddTab({ Name = "Diagnostico", Icon = "stethoscope" })
local diagnosticSection = diagnosticTab:AddSection({ Name = "VERIFICAR SISTEMA", Position = "Center" })
local diagnosticReport = diagnosticSection:AddParagraph({
    Name = "Situacao atual", RichText = false,
    Content = "Clique em Verificar integracao para conferir estilos, habilidades, saldo e ultimo evento sem realizar giros.",
})
diagnosticSection:AddButton({
    Name = "Verificar integracao",
    Callback = function()
        local lines = {}
        for _, key in ipairs({ "style", "ability" }) do
            local mode = modes[key]
            local equipped, slot = getEquipped(mode)
            local remote = getRemote(mode.service, "Roll", 0)
            table.insert(lines, mode.plural .. ": atual " .. tostring(getCurrent(mode) or "indisponivel")
                .. " | slot " .. tostring(slot or "indisponivel") .. ": " .. tostring(equipped or "indisponivel")
                .. " | giro " .. (remote and "OK" or "AUSENTE")
                .. " | saldo " .. balanceText(readResource(mode, mode.settings.spinType)))
        end
        local operation = controller.rejoining and "Reconectando" or (busy and "Em operacao" or "Aguardando acao")
        if state.pendingBatch and state.pendingBatch.reason == "rollback" then operation = operation .. " | aguardando devolucao do lote" end
        table.insert(lines, "Situacao: " .. operation .. " | HTTP POST: " .. (getRequestFunction() and "disponivel" or "indisponivel")
            .. " | Webhook: " .. (validWebhook(state.webhook) and "configurado" or "ausente/invalido"))
        table.insert(lines, "Ultimo evento: " .. tostring(diagnostics[#diagnostics] or "nenhum"))
        diagnosticReport:SetContent(table.concat(lines, "\n"))
        flushDiagnostics()
        notify("Diamond Store | Diagnostico", "Resultado atualizado nesta aba. Nenhum giro realizado.", 5)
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
local autoStartControl = configSection:AddToggle({
    Name = "Iniciar automaticamente ao executar",
    Default = state.autoStart,
    Callback = function(value)
        if not ready then return end
        state.autoStart = value == true
        if state.autoStart then state.paused = false end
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
    Name = "Carregar configuracao",
    Callback = function()
        if busy or controller.preparing or controller.rejoining or (controller.inFlight or 0) > 0 then
            notify("Diamond Store", "Aguarde a operacao atual antes de carregar as preferencias."); return
        end
        local ok, data = pcall(function()
            if type(isfile) ~= "function" or type(readfile) ~= "function" then return nil end
            local path = isfile(STATE_FILE) and STATE_FILE or (isfile(LEGACY_STATE_FILE) and LEGACY_STATE_FILE or nil)
            return path and HttpService:JSONDecode(readfile(path)) or nil
        end)
        if not ok or type(data) ~= "table" then notify("Diamond Store", "Nenhuma configuracao valida encontrada."); return end
        if (data.userId and data.userId ~= LocalPlayer.UserId) or (data.placeId and data.placeId ~= game.PlaceId) then
            notify("Diamond Store", "Essa configuracao pertence a outra conta ou jogo."); return
        end
        local wasReady = ready
        ready = false
        controller.autoMode, controller.requestedMode = nil, nil
        local applied, err = pcall(function()
            for _, key in ipairs({ "style", "ability" }) do
                local mode = modes[key]
                local prefs = defaults()
                loadMode(prefs, key == "style" and data or data.ability)
                loadMode(mode.settings, prefs)
                mode.pendingTargets = {}
                for i = 1, 4 do
                    mode.pendingTargets[i] = prefs.targets[i] ~= "" and prefs.targets[i] or prefs.pendingTargets[i]
                    mode.settings.targets[i] = ""
                end
                mode.settings.pendingTargets = mode.pendingTargets
                mode.settings.target = ""
                mode.limitValid = true
                mode.spinControl:SetValue(prefs.spinType)
                mode.limitControl:SetValue(tostring(prefs.limit))
                mode.rarityControl:SetValue(prefs.rarity)
                mode.refreshCatalog(true)
                mode.setAutoState(false)
            end
            if type(data.webhook) == "string" then state.webhook = trim(data.webhook) end
            if type(data.webhookEnabled) == "boolean" then state.webhookEnabled = data.webhookEnabled end
            if type(data.autoStart) == "boolean" then state.autoStart = data.autoStart end
            webhookControl:SetValue(state.webhook)
            webhookToggle:SetValue(state.webhookEnabled)
            autoStartControl:SetValue(state.autoStart)
        end)
        ready = wasReady
        if applied then saveState() end
        if not applied then record("Falha ao aplicar preferencias: " .. tostring(err)) end
        notify("Diamond Store", applied and "Configuracao carregada. Use Girar automaticamente para iniciar."
            or "Nao consegui aplicar a configuracao aos controles.", 6)
    end,
})
configSection:AddButton({
    Name = "Parar tudo",
    Callback = function()
        pendingResumeCancelled = true
        controller.autoMode = nil
        controller.requestedMode = nil
        if activeRun then activeRun.cancelled = true end
        if controller.rejoinRun then controller.rejoinRun.cancelled = true end
        state.resumeMode = ""
        state.resumeFlow = nil
        state.paused = true
        controller.rejoining = false
        for _, mode in pairs(modes) do if mode.setAutoState then mode.setAutoState(false) end end
        saveState()
        flushDiagnostics()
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
            .. "A retomada usa queue_on_teleport do executor ou AutoExec. Durante a recuperacao, novos lotes aguardam o saldo original. A conferencia e as reconexoes continuam automaticamente.", 12)
    end,
})

local resume = state.resumeMode
local hadSavedSelection = {}
for _, key in ipairs({ "style", "ability" }) do
    local mode = modes[key]
    for i = 1, 4 do
        if mode.settings.targets[i] ~= "" or (mode.pendingTargets[i] and mode.pendingTargets[i] ~= "") then hadSavedSelection[key] = true end
    end
end
if state.autoStart and not state.paused then
    controller.autoMode = state.pendingBatch and state.pendingBatch.mode
        or (modes[resume] and resume or (hadSavedSelection[state.lastMode] and state.lastMode or nil))
end
saveState()

local function maybeAutoStart()
    if not ready or not controller.alive or controller.preparing or busy or controller.rejoining or pendingResumeCancelled then return end
    local wanted = controller.requestedMode or controller.autoMode
    local mode = modes[wanted]
    if mode then
        mode.refreshCatalog(false)
        if selectedText(mode.settings) ~= "nenhum" then
            local automatic = controller.requestedMode == nil
            controller.requestedMode, controller.autoMode = nil, nil
            record(mode.plural .. ": iniciando a aba escolhida; retomada=" .. tostring(automatic) .. ".")
            startMode(mode, automatic)
        end
    end
end

local function prepareActiveCatalog()
    if controller.preparing or busy or controller.rejoining or not controller.alive or pendingResumeCancelled then return end
    local key = controller.requestedMode or controller.autoMode or controller.catalogRequested
        or (not controller.initialPrepared and state.lastMode or nil)
    local mode = modes[key]
    if not mode then maybeAutoStart(); return end
    controller.preparing = true
    local ok, err = pcall(function()
        prepareGamePanel(mode, false)
        mode.refreshCatalog(false)
    end)
    controller.preparing = false
    controller.initialPrepared = true
    if catalogCount(mode) > 0 and controller.catalogRequested == key then controller.catalogRequested = nil end
    if not ok then record("Falha na preparacao da aba " .. key .. ": " .. tostring(err)) end
    maybeAutoStart()
end

local catalogElapsed, lastPreparation = 0, -100
local refreshSignal = RunService.Heartbeat:Connect(function(dt)
    if not controller.alive or controller.rejoining then return end
    catalogElapsed = catalogElapsed + (tonumber(dt) or 0)
    if catalogElapsed >= 1 then
        catalogElapsed = 0
        controller.maintenanceRequested = true
    end
end)
table.insert(controller.connections, refreshSignal)

controller.maintenanceWorker = function()
    while controller.alive do
        task.wait(0.1)
        if controller.alive and ready and controller.maintenanceRequested
            and not busy and not controller.rejoining and not controller.preparing then
            controller.maintenanceRequested = false
            local ok, err = pcall(function()
                for _, key in ipairs({ "style", "ability" }) do
                    local mode = modes[key]
                    local refreshed, count = pcall(mode.refreshCatalog, false)
                    if not refreshed and not mode.refreshError then
                        mode.refreshError = true
                        record(mode.plural .. ": " .. tostring(count))
                    elseif refreshed then mode.refreshError = false end
                end
                local wanted = controller.requestedMode or controller.autoMode or controller.catalogRequested
                if modes[wanted] and not pendingResumeCancelled and os.clock() - lastPreparation >= 5 then
                    lastPreparation = os.clock()
                    prepareActiveCatalog()
                end
                maybeAutoStart()
            end)
            if not ok then record("Manutencao do painel: " .. tostring(err)) end
        end
    end
end
task.spawn(controller.maintenanceWorker)

task.delay(2, function()
    if not controller.alive then return end
    ready = true
    controller.loading = false
    lastPreparation = os.clock()
    prepareActiveCatalog()
    notify("Diamond Store", "Lista da aba escolhida atualizada automaticamente. Escolha ate quatro alvos. A outra tela so sera preparada quando voce a escolher.", 9)
end)
