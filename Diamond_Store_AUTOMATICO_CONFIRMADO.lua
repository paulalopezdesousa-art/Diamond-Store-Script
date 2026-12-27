-- DIAMOND_STORE_ENGINE single-mode-v11
-- Compatibilidade de retomada: DIAMOND_STORE_ENGINE single-mode-v10; DIAMOND_STORE_ENGINE single-mode-v9; DIAMOND_STORE_ENGINE single-mode-v8; DIAMOND_STORE_ENGINE single-mode-v7; DIAMOND_STORE_ENGINE single-mode-v6; DIAMOND_STORE_ENGINE single-mode-v5; DIAMOND_STORE_ENGINE single-mode-v4; DIAMOND_STORE_ENGINE single-mode-v3; DIAMOND_STORE_ENGINE single-mode-v2.
-- DIAMOND STORE | Sem espera por devolucao ou lote pendente; parada no alvo preservada.
-- Nome em retorno/evento nao anuncia premio: exige consenso estavel da tela e do slot.
-- Auto Spin / Configs; quatro alvos por tipo; quantidade 1-100; catalogo atualizavel sem recriar o painel.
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
local PROFILE_FILE = "DiamondStore_Profiles_" .. tostring(LocalPlayer.UserId) .. "_" .. tostring(game.PlaceId) .. ".json"
local CURRENT_SLOT = "Atual (equipado)"
local DEFAULT_LIMIT = 10
local RESULT_TIMEOUT = 10
local SELF_URL = "https://raw.githubusercontent.com/paulalopezdesousa-art/Diamond-Store-Script/main/Diamond_Store_AUTOMATICO_CONFIRMADO.lua"
-- O carregador pode fornecer a URL da revisao exata. Essa mesma revisao
-- sera reutilizada no relogin, sem depender da propagacao do cache de main.
local suppliedUrl, suppliedResume = ...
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
local controller = { version = "single-mode-v11", alive = true, loading = true, connections = {}, dropdowns = {} }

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
    return { target = "", targets = { "", "", "", "" }, pendingTargets = { "", "", "", "" }, spinType = "Normal", limit = DEFAULT_LIMIT, rarity = "", slot = "", enabled = false }
end

-- Campos antigos de estilo e webhook continuam compativeis.
local state = defaults()
state.webhook = ""
state.webhookEnabled = false
state.ability = defaults()
state.lastMode = "style"
state.resumeMode = ""
state.autoStart = false
state.openUI = "RightShift"
state.stopGeneration = 0
state.resumeVersion = ""
state.resumeFlow = nil
state.paused = false
state.pendingBatch = nil
state.unfinished = nil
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
    if source.slot == "" or (type(source.slot) == "string" and source.slot:match("^Slot[1-9]%d*$") and #source.slot <= 7) then destination.slot = source.slot end
    destination.enabled = source.enabled == true
end

local function loadUnfinished(value)
    if type(value) ~= "table" or (value.mode ~= "style" and value.mode ~= "ability") then return nil end
    if value.phase ~= "rolling" and value.phase ~= "rollback_attempted" then return nil end
    return { mode = value.mode, phase = value.phase,
        beforeName = type(value.beforeName) == "string" and value.beforeName or "",
        possibleTarget = value.possibleTarget == true }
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
        local legacyPending = type(data.pendingBatch) == "table" or type(data.resumeFlow) == "table"
        state.paused = not legacyPending and data.paused == true
        state.stopGeneration = math.max(0, math.floor(tonumber(data.stopGeneration) or 0))
        state.resumeVersion = type(data.resumeVersion) == "string" and data.resumeVersion or ""
        if type(data.openUI) == "string" then state.openUI = data.openUI end
        state.unfinished = loadUnfinished(data.unfinished)
        if legacyPending then record("Pendencia antiga ignorada: giros sem espera pela devolucao do saldo.") end
    end
    if type(data.autoStart) == "boolean" then state.autoStart = sameAccount and data.autoStart end
    if data.lastMode == "style" or data.lastMode == "ability" then state.lastMode = data.lastMode end
    if sameAccount and not data.pendingBatch and not data.resumeFlow
        and (data.resumeMode == "style" or data.resumeMode == "ability") then state.resumeMode = data.resumeMode end
end)

-- Configuracoes nomeadas ficam separadas do diario de uma rodada em andamento.
local function copyTable(value)
    if type(value) ~= "table" then return value end
    local result = {}
    for key, item in pairs(value) do result[key] = copyTable(item) end
    return result
end

local function openKey(value)
    local name = type(value) == "string" and value:gsub("^Enum%.KeyCode%.", "") or "RightShift"
    local ok, key = pcall(function() return Enum.KeyCode[name] end)
    return ok and key and name ~= "Unknown" and name or "RightShift"
end

local function profileName(value)
    if type(value) ~= "string" then return nil end
    local name = trim(value)
    if name == "" or #name > 64 or name:find("[%c]") or name == NONE then return nil end
    return name
end

local function normalizeProfile(value)
    if type(value) ~= "table" or type(value.style) ~= "table" or type(value.ability) ~= "table" then return nil end
    local result = { style = defaults(), ability = defaults(), openUI = openKey(value.openUI),
        lastMode = value.lastMode == "ability" and "ability" or "style",
        webhook = type(value.webhook) == "string" and trim(value.webhook) or "", webhookEnabled = value.webhookEnabled == true }
    for _, key in ipairs({ "style", "ability" }) do
        local prefs = value[key]
        local amount = tonumber(prefs.limit)
        if not amount or amount % 1 ~= 0 or amount < 1 or amount > 100 then return nil end
        loadMode(result[key], prefs)
    end
    -- Uma unica rodada controla a tela e a reconexao de cada vez.
    if result.style.enabled and result.ability.enabled then result[result.lastMode == "style" and "ability" or "style"].enabled = false end
    return result
end

local function emptyProfiles()
    return { version = 1, userId = LocalPlayer.UserId, placeId = game.PlaceId, selected = "", autoLoad = false, profiles = {} }
end

local function readProfiles()
    if type(isfile) ~= "function" or type(readfile) ~= "function" then return emptyProfiles() end
    local ok, result = pcall(function()
        if not isfile(PROFILE_FILE) then return emptyProfiles() end
        local data = HttpService:JSONDecode(readfile(PROFILE_FILE))
        assert(type(data) == "table" and data.version == 1 and type(data.profiles) == "table", "Arquivo de configs invalido")
        assert(data.userId == LocalPlayer.UserId and data.placeId == game.PlaceId, "Configs de outra conta ou jogo")
        local cleaned = emptyProfiles()
        local count = 0
        for name, profile in pairs(data.profiles) do
            local safeName, safeProfile = profileName(name), normalizeProfile(profile)
            if safeName == name and safeProfile and count < 50 then cleaned.profiles[name] = safeProfile; count = count + 1 end
        end
        cleaned.selected = type(data.selected) == "string" and cleaned.profiles[data.selected] and data.selected or ""
        cleaned.autoLoad = data.autoLoad == true and cleaned.selected ~= ""
        return cleaned
    end)
    if not ok then return nil, tostring(result) end
    return result
end

local profileStore, profileReadError = readProfiles()
if not profileStore then
    profileStore = emptyProfiles()
    record("Configuracoes nomeadas nao carregadas: " .. tostring(profileReadError))
end
local startupMode
local queuedContinuation = type(suppliedResume) == "table" and suppliedResume.continueRun == true
    and suppliedResume.userId == LocalPlayer.UserId and suppliedResume.placeId == game.PlaceId
    and (suppliedResume.mode == "style" or suppliedResume.mode == "ability")
local staleContinuation = queuedContinuation and (tonumber(suppliedResume.stopGeneration) or -1) < state.stopGeneration
if queuedContinuation and not staleContinuation then
    loadMode(suppliedResume.mode == "style" and state or state.ability, suppliedResume)
    startupMode = suppliedResume.mode
    state.lastMode, state.resumeMode = startupMode, startupMode
    state.autoStart, state.paused = true, false
    if suppliedResume.unfinished == false then state.unfinished = nil
    elseif suppliedResume.unfinished ~= nil then state.unfinished = loadUnfinished(suppliedResume.unfinished) end
elseif not staleContinuation and state.resumeVersion == controller.version and not state.paused
    and state.autoStart and (state.resumeMode == "style" or state.resumeMode == "ability") then
    -- AutoExec tambem pode continuar uma rodada iniciada manualmente nesta versao.
    startupMode = state.resumeMode
elseif not staleContinuation and profileStore.autoLoad then
    local profile = profileStore.profiles[profileStore.selected]
    if profile then
        loadMode(state, profile.style)
        loadMode(state.ability, profile.ability)
        state.openUI, state.lastMode = profile.openUI, profile.lastMode
        state.webhook, state.webhookEnabled = profile.webhook, profile.webhookEnabled
        startupMode = profile[profile.lastMode].enabled and profile.lastMode
            or (profile.style.enabled and "style" or (profile.ability.enabled and "ability" or nil))
        state.paused = false
        record("Auto Load Config: " .. profileStore.selected .. (startupMode and "; Auto Spin salvo ativado." or "; sem Auto Spin ativado."))
    end
end
if not startupMode then state.autoStart = false; state.resumeMode = "" end
state.enabled, state.ability.enabled = false, false
state.resumeFlow, state.pendingBatch = nil, nil


local function saveState()
    state.resumeFlow, state.pendingBatch = nil, nil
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
    state.unfinished = nil
    state.stopGeneration = state.stopGeneration + 1
    state.resumeVersion = ""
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
    Keybind = openKey(state.openUI),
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
state.openUI = openKey(state.openUI)
Window.Keybind = state.openUI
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
record("Painel ModernV2 original carregado. Versao single-mode-v11: sem espera por devolucao ou lote pendente.")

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

-- Arquivo de preferencias e opcional para girar; a retomada tambem leva a selecao.
local function checkpoint(run, reason, persist)
    state.resumeMode = run.mode.key
    state.resumeVersion = controller.version
    state.resumeFlow, state.pendingBatch = nil, nil
    return persist == false or saveState()
end

local function balanceText(value)
    if not value then return "indisponivel" end
    return value.kind .. "=" .. tostring(value.amount) .. (value.yen and (", yen=" .. tostring(value.yen)) or "")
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
        if not controller.alive or (run and run.cancelled) then
            controller.inFlight = math.max(0, (controller.inFlight or 0) - 1)
            return
        end
        if run then run.rollbackDispatched = true end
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

local function rememberTargetSuspicion(run)
    run.suspectedTarget = true
    local previous = state.unfinished
    if previous and previous.mode == run.mode.key and previous.phase == "rolling" and not previous.possibleTarget then
        previous.possibleTarget = true
        saveState()
    end
end

-- Sem consenso entre a tela e o slot, nao anuncia sucesso e nao envia outro giro.
local function stableEquipped(run, before, hint, initial)
    local deadline = os.clock() + RESULT_TIMEOUT
    local candidate, candidateSlot, since
    while true do
        if run.cancelled or not controller.alive then return "stopped" end
        local current = getCurrent(run.mode)
        local equipped, slot = getEquipped(run.mode)
        if run.slot and slot ~= run.slot then
            local status, value, actualSlot = readRunSlot(run, deadline - os.clock())
            if status ~= "ready" then return status, value end
            equipped, slot, current = value, actualSlot, getCurrent(run.mode)
            candidate, candidateSlot, since = nil, nil, nil
        end
        if not initial and (targetMatches(run, current) or targetMatches(run, equipped)) then rememberTargetSuspicion(run) end
        if run.eventResult then
            local eventName, eventTarget = resultName(run, table.unpack(run.eventResult, 1, run.eventResult.n))
            if eventTarget then rememberTargetSuspicion(run) end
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
                    and (changed or run.directResult)
                if clearNonTarget then
                    local entry = run.catalog[norm(equipped)]
                    return "confirmed", entry and entry.name or equipped
                end
                if candidateSlot ~= slot or not sameResult(run, candidate, equipped) then
                    candidate, candidateSlot, since = equipped, slot, os.clock()
                end
                local stability = UI_STABLE_TIME
                if os.clock() - since >= stability then
                    local entry = run.catalog[norm(equipped)]
                    local name = entry and entry.name or equipped
                    if initial then
                        run.slot = slot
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

-- Uma unica tentativa por encerramento; nunca sobrepoe um pedido pendente
-- nem aplica rollback quando ha indicacao de um dos alvos escolhidos.
local function tryRoundRollback(run, reason)
    if run.cancelled or not controller.alive or run.rollbackAttempted then return false end
    local observed, current, equipped = pcall(function() return getCurrent(run.mode), getEquipped(run.mode) end)
    local previous = state.unfinished
    if not observed or run.suspectedTarget or run.confirmedTarget
        or (previous and previous.mode == run.mode.key and previous.possibleTarget)
        or targetMatches(run, current) or targetMatches(run, equipped) then
        if observed and (targetMatches(run, current) or targetMatches(run, equipped)) then rememberTargetSuspicion(run) end
        record(run.mode.plural .. ": rollback preservado para conferir possivel alvo; motivo=" .. tostring(reason) .. ".")
        return false
    end
    if (controller.inFlight or 0) > 0 then
        record(run.mode.plural .. ": pedido ainda em andamento; tentativa de rollback adiada para a retomada.")
        return false
    end
    run.rollbackAttempted = true
    run.rollbackDispatched = false
    record(run.mode.plural .. ": tentativa de rollback antes de continuar; motivo=" .. tostring(reason) .. ".")
    local ok, success, response = pcall(dataRollback, run)
    if run.rollbackDispatched and state.unfinished and state.unfinished.mode == run.mode.key then
        state.unfinished.phase = "rollback_attempted"
        saveState()
    end
    if not run.cancelled then
        record("Rollback: " .. ((ok and success and response ~= false)
            and "chamada concluida; devolucao nao verificada" or "chamada falhou, foi recusada ou nao foi enviada")
            .. ". Retomada sem espera por saldo.")
    end
    return run.rollbackDispatched
end

local function invokeRoll(run, remote)
    if run.cancelled or not controller.alive then return nil, "stopped" end
    if not run.journalStarted then
        state.unfinished = { mode = run.mode.key, phase = "rolling", beforeName = run.beforeName or "", possibleTarget = false }
        run.journalStarted = true
        state.resumeMode, state.resumeVersion = run.mode.key, controller.version
        saveState() -- melhor esforco; nao condiciona o envio do giro
    end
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
    run.resultAt = os.clock()
    return reply
end

local function runRolls(run)
    if run.cancelled then return "stopped" end
    local initialStatus, initialName, initialSlot = stableEquipped(run, nil, nil, true)
    if initialStatus ~= "initial" then return initialStatus, initialName end
    run.beforeName = initialName
    run.slot = initialSlot
    if targetMatches(run, initialName) then return "already", initialName end
    local previous = state.unfinished
    if previous and previous.mode == run.mode.key and previous.phase == "rolling" then
        record(run.mode.plural .. ": retomando rodada interrompida antes de enviar novos giros.")
        tryRoundRollback(run, "interrupcao anterior")
        if run.cancelled then return "stopped" end
    end
    state.unfinished = nil
    run.rollbackAttempted, run.rollbackDispatched = false, false
    run.baseline = readResource(run.mode, run.spinType) -- somente telemetria; nao bloqueia pedidos
    local roll = getRemote(run.mode.service, "Roll", 8)
    if not roll then return "error", run.mode.service .. "/Roll nao encontrado." end
    local event = getRemote(run.mode.service, "PlayRollCutscene", 0, true)
    if event then
        run.eventConnection = event.OnClientEvent:Connect(function(...)
            if not run.cancelled and run.pending then
                run.eventResult = table.pack(...)
                local _, possibleTarget = resultName(run, ...)
                if possibleTarget then rememberTargetSuspicion(run) end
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
        run.resultChecked = false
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
            run.requestAt = os.clock()
            run.unconfirmed = true
            run.done = run.done + 1
            local callStatus
            reply, callStatus = invokeRoll(run, roll)
            if run.cancelled then return "stopped" end
            if not reply then return callStatus or "uncertain", "Servidor sem resposta ao giro; reconectando para verificar o resultado." end
            if not reply[1] then return "uncertain", "Falha na resposta de giro; reconectando para verificar antes de gastar novamente." end
            run.resultAt = os.clock()
            if reply[2] ~= false then break end
            record(run.mode.plural .. ": pedido recusado, tentativa " .. attempt .. ".")
            local _, possible = resultName(run, table.unpack(reply, 2, reply.n))
            if possible then rememberTargetSuspicion(run) end
            if possible or run.suspectedTarget then
                return "uncertain", "Pedido recusado com indicacao de alvo. Parei para conferir; nao anunciei que foi obtido."
            end
            if resourceSpent(run.requestResource, readResource(run.mode, run.spinType, run.requestResource and run.requestResource.kind)) then
                return "uncertain", "Saldo mudou apesar da resposta de recusa; verificando em outra conexao."
            end
            run.done = run.done - 1
            run.unconfirmed = false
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
            if possible then rememberTargetSuspicion(run) end
            if hint and not possible then
                for i = 2, reply.n do
                    if type(reply[i]) == "string" and sameResult(run, reply[i], hint) then run.directResult = true end
                end
            end
            record(run.mode.plural .. ": pedido " .. run.done .. "/" .. run.limit .. "; lendo resultado.")
            run.resultChecked = true
            local status, name = stableEquipped(run, last, hint, false)
            run.pending = false
            if status ~= "confirmed" then return status, name end
            last = name
            run.beforeName = name
            run.unconfirmed = false
            run.suspectedTarget = false
            if state.unfinished and state.unfinished.mode == run.mode.key and state.unfinished.possibleTarget then
                state.unfinished.possibleTarget = false
                saveState()
            end
            run.recoveries = 0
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
    state.unfinished = nil
    state.stopGeneration = state.stopGeneration + 1
    state.resumeVersion = ""
    if mode.setAutoState then mode.setAutoState(false) end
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
            for _, control in ipairs(mode.controls or {}) do control:SetValue({}) end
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

-- Seleciona o slot pelo proprio botao de equipamento do jogo. Nao adivinha argumentos de remotes.
local function slotEntries(mode)
    local panel = panelFor(mode)
    local parent = panel and panel:FindFirstChild("LeftSidePanel")
    local entries = {}
    for _, slot in ipairs(parent and parent:GetChildren() or {}) do
        local number = tonumber(slot.Name:match("^Slot(%d+)$"))
        local title, status = slot:FindFirstChild("Title"), slot:FindFirstChild("Subheader")
        if number and title then
            local name, header = textOf(title), norm(textOf(status))
            if usableName(name) and header ~= "locked" and header ~= "bloqueado" then
                table.insert(entries, { id = slot.Name, number = number, root = slot })
            end
        end
    end
    table.sort(entries, function(a, b) return a.number < b.number end)
    return entries
end

local function selectRunSlot(run)
    if not run.slot or run.slot == "" then return true end
    local entry
    for _, candidate in ipairs(slotEntries(run.mode)) do if candidate.id == run.slot then entry = candidate; break end end
    if not entry then return false, "O slot escolhido nao esta disponivel ou esta bloqueado: " .. run.slot end
    local _, equipped = getEquipped(run.mode)
    if equipped == run.slot then return true end
    local button
    local function isButton(object) return object:IsA("GuiButton") or object:IsA("TextButton") or object:IsA("ImageButton") end
    if isButton(entry.root) then button = entry.root end
    if not button then
        for _, child in ipairs(entry.root:GetDescendants()) do
            local name = norm(child.Name)
            if isButton(child) and (name == "select" or name == "selectbtn" or name == "selectbutton"
                or name == "equip" or name == "equipbtn" or name == "equipbutton" or name == "button") then button = child; break end
        end
    end
    if not button or not activateGameButton(button) then return false, "Nao consegui acionar o botao do slot " .. run.slot .. ". Nenhum giro enviado." end
    local deadline = os.clock() + RESULT_TIMEOUT
    repeat
        if run.cancelled or not controller.alive then return false, "Operacao cancelada." end
        local name, currentSlot = getEquipped(run.mode)
        if currentSlot == run.slot and name and sameResult(run, name, getCurrent(run.mode)) then return true end
        RunService.Heartbeat:Wait()
    until os.clock() >= deadline
    return false, "O jogo nao confirmou a selecao do slot " .. run.slot .. ". Nenhum giro enviado."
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

local function queueResume(run)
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
    local settings = run.mode.settings
    local resume = string.format("{userId=%d,placeId=%d,mode=%q,spinType=%q,limit=%d,rarity=%q,autoStart=%s,targets={%q,%q,%q,%q}}",
        LocalPlayer.UserId, game.PlaceId, run.mode.key, settings.spinType, settings.limit, settings.rarity,
        tostring(state.autoStart), settings.targets[1], settings.targets[2], settings.targets[3], settings.targets[4])
    resume = resume:sub(1, -2) .. string.format(",continueRun=true,stopGeneration=%d,slot=%q}", state.stopGeneration, settings.slot or "")
    local interrupted = state.unfinished
    local journal = interrupted and string.format("{mode=%q,phase=%q,beforeName=%q,possibleTarget=%s}",
        interrupted.mode, interrupted.phase, interrupted.beforeName, tostring(interrupted.possibleTarget)) or "false"
    resume = resume:sub(1, -2) .. ",unfinished=" .. journal .. "}"
    local loader = 'local ok,err=pcall(function() local s=game:HttpGet("' .. resumeUrl .. '"); '
        .. 'assert(type(s)=="string" and s:find("DIAMOND_STORE_ENGINE single-mode-v11",1,true),'
        .. '"Atualize o arquivo Diamond_Store_AUTOMATICO_CONFIRMADO.lua no GitHub para esta versao."); '
        .. 'local f,e=loadstring(s); assert(f,e); f("' .. resumeUrl .. '",' .. resume .. ') end); if not ok then warn("[Diamond Store] Retomada: "..tostring(err)) end'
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
    if run.done > 0 then
        tryRoundRollback(run, reason)
        if run.cancelled or not controller.alive then return false end
    elseif run.journalStarted and not run.unconfirmed then
        state.unfinished = nil
    end
    if reason == "verify" then
        run.recoveries = math.min((run.recoveries or 0) + 1, 3)
    end
    if not checkpoint(run, reason) then
        record("Preferencias nao gravadas no arquivo; a retomada enfileirada leva a selecao atual.")
    end
    controller.rejoining = true
    controller.rejoinRun = run
    controller.autoMode, controller.requestedMode, controller.catalogRequested = nil, nil, nil
    local queued = queueResume(run)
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
    local rejoinDelay = reason == "verify" and math.min(15, 2 ^ (run.recoveries or 1)) or 0.2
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
    local catalog = getCatalog(mode, settings.spinType)
    local targetSet, selected, targetsValid = {}, {}, true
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
        rarity = settings.rarity, targetsValid = targetsValid,
        slot = settings.slot ~= "" and settings.slot or nil,
        catalog = catalog, cancelled = false,
    }
    -- Alvo, tipo e limite ficam fixos durante a rodada; mudancas valem na proxima.
    state.paused = false
    state.autoStart = true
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
                local slotOk, slotMessage = selectRunSlot(run)
                if not slotOk then run.hardStop = true; return "error", slotMessage end
                return runRolls(run)
            end)
            run.pending = false
            if run.eventConnection then pcall(function() run.eventConnection:Disconnect() end); run.eventConnection = nil end
            if not ok then
                record("Falha durante a rodada: " .. tostring(status))
                status, info = "error", "Erro ao ler os dados do jogo. Abra novamente a tela e tente iniciar."
            end
            if run.cancelled then status = "stopped" end
            -- Uma resposta quebrada ainda pode ter concedido um alvo. Faz a
            -- mesma leitura de resultado antes de qualquer tentativa de rollback.
            if (status == "uncertain" or status == "error") and not run.hardStop
                and run.done > 0 and not run.resultChecked and (controller.inFlight or 0) == 0 then
                run.resultChecked = true
                local checked, finalStatus, finalName = pcall(stableEquipped, run, run.beforeName, nil, false)
                if checked and finalStatus == "found" then status, info = "found", finalName end
                if run.cancelled then status = "stopped" end
            end
            if status == "found" and not run.confirmedTarget then
                status, info = "uncertain", "Indicacao de alvo sem confirmacao final. Nenhum sucesso foi anunciado."
            end
            record(mode.plural .. ": resultado " .. tostring(status) .. ", pedidos do lote " .. run.done .. ". " .. tostring(info or ""))

            if status == "found" then
                state.unfinished = nil
                state.resumeMode, state.resumeFlow, state.pendingBatch = "", nil, nil
                state.paused = true
                saveState()
                local entry = run.catalog[norm(info)]
                local name = entry and entry.name or info
                notify("Diamond Store | Alvo obtido!", tostring(name), 6)
                sendTargetToDiscord(run, name)
            elseif status == "already" then
                state.unfinished = nil
                state.resumeMode, state.resumeFlow, state.pendingBatch = "", nil, nil
                state.paused = true
                saveState()
                notify("Diamond Store", "O alvo ja estava equipado. Nenhum giro ou webhook enviado.", 5)
            elseif status == "limit" or (status == "rejected" and run.done > 0) then
                checkpoint(run, "rollback")
                notify("Diamond Store | " .. mode.plural, "Rodada sem alvo. Tentando rollback e reconexao; sem esperar confirmacao de saldo.", 6)
                if not run.cancelled then beginRejoin(run, "rollback") end
            elseif status == "resync" then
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
        if not controller.rejoining and mode.setAutoState then mode.setAutoState(false); saveState() end
        flushDiagnostics()
    end)
end

local autoSpinTab = Window:AddTab({ Name = "Auto Spin", Icon = "crosshairs", Type = "Double" })
local function buildModeTab(mode)
    local style = mode.key == "style"
    local prefix = style and "Style" or "Ability"
    local section = autoSpinTab:AddSection({ Name = style and "STYLES SECRET+" or "ABILITIES SECRET+", Position = style and "Left" or "Right" })
    local settings = mode.settings
    mode.pendingTargets, mode.controls, mode.limitValid = {}, {}, true
    for i = 1, 4 do
        mode.pendingTargets[i] = settings.targets[i] ~= "" and settings.targets[i] or (settings.pendingTargets[i] or "")
        settings.targets[i] = ""
    end
    settings.pendingTargets, settings.target = mode.pendingTargets, ""
    local catalog, cachedValues, optionMap, optionLabels, signature = {}, { NONE }, {}, {}, nil
    local updating = false
    local function refreshCatalog(force)
        if updating or not controller.alive then return #cachedValues - 1 end
        catalog = getCatalog(mode, settings.spinType)
        local entries, seen = {}, {}
        for _, entry in pairs(catalog) do
            if entry.selectable and not seen[norm(entry.id)] then seen[norm(entry.id)] = true; table.insert(entries, entry) end
        end
        table.sort(entries, function(a, b) return a.rarity == b.rarity and a.name:lower() < b.name:lower() or (a.rarity ~= b.rarity and a.rarity < b.rarity) end)
        local values, maps, labels = { NONE }, {}, {}
        for _, entry in ipairs(entries) do
            local label = entry.name .. " [" .. entry.rarity .. "]"
            table.insert(values, label); maps[label], labels[norm(entry.id)] = entry, label
        end
        local nextSignature = table.concat(values, "\n")
        local changed = signature ~= nextSignature
        optionMap, optionLabels, cachedValues = maps, labels, values
        updating = true
        local stateChanged, selected = false, {}
        local ok, err = pcall(function()
            for i = 1, 4 do
                local raw = settings.targets[i] ~= "" and settings.targets[i] or mode.pendingTargets[i]
                local entry = raw and catalog[norm(raw)]
                if entry and entry.selectable then
                    selected[optionLabels[norm(entry.id)]] = true
                    if settings.targets[i] ~= entry.name then stateChanged = true end
                    settings.targets[i], mode.pendingTargets[i] = entry.name, ""
                elseif raw and raw ~= "" then
                    if settings.targets[i] ~= "" then stateChanged = true end
                    mode.pendingTargets[i], settings.targets[i] = raw, ""
                end
            end
            if mode.targetControl then
                if force or changed then mode.targetControl:SetValues(values) end
                if force or changed or stateChanged then mode.targetControl:SetValue(selected) end
            end
        end)
        updating = false
        if not ok then error("Falha ao atualizar Select " .. prefix .. ": " .. tostring(err)) end
        signature, settings.target = nextSignature, settings.targets[1]
        if stateChanged and ready then saveState() end
        return #entries
    end
    mode.refreshCatalog = refreshCatalog
    refreshCatalog(false)
    local initial = {}
    for i = 1, 4 do
        local entry = catalog[norm(settings.targets[i])]
        if entry then initial[optionLabels[norm(entry.id)]] = true end
    end
    mode.targetControl = section:AddDropdown({
        Name = style and "Select Style" or "Select Abilities", Values = cachedValues, Default = initial,
        Flag = mode.key .. "_targets", Multi = true, Search = true, Size = 170, AutoUpdate = false, AutoSelectFirst = false,
        Callback = function(value)
            if not ready or updating or mode.uiUpdating or type(value) ~= "table" then return end
            local names, seen, clear = {}, {}, value[NONE] == true
            if not clear then
                for _, label in ipairs(cachedValues) do
                    if value[label] == true then
                        local entry = optionMap[label]
                        local fresh = entry and getCatalog(mode, settings.spinType)[norm(entry.id)]
                        if fresh and fresh.selectable and not seen[norm(fresh.id)] then
                            table.insert(names, fresh.name); seen[norm(fresh.id)] = true
                        end
                    end
                end
            end
            if #names > 4 then
                refreshCatalog(true)
                notify("Diamond Store", "Escolha no maximo quatro alvos por tipo.")
                return
            end
            for i = 1, 4 do settings.targets[i], mode.pendingTargets[i] = names[i] or "", "" end
            settings.target, state.lastMode = settings.targets[1], mode.key
            refreshCatalog(true)
            saveState()
        end,
    })
    table.insert(mode.controls, mode.targetControl)
    table.insert(controller.dropdowns, mode.targetControl)
    if mode.targetControl.OpenSignal then
        table.insert(controller.connections, mode.targetControl.OpenSignal:Connect(function(open)
            if open and controller.alive and refreshCatalog(false) == 0 and not busy and not controller.rejoining then controller.catalogRequested = mode.key end
        end))
    end
    mode.spinControl = section:AddDropdown({
        Name = prefix .. " Spin Type", Values = { "Normal", "Lucky" }, Default = settings.spinType,
        Callback = function(value)
            if not ready or mode.uiUpdating or (value ~= "Normal" and value ~= "Lucky") then return end
            settings.spinType, state.lastMode = value, mode.key
            refreshCatalog(true); saveState()
        end,
    })
    table.insert(controller.dropdowns, mode.spinControl)
    local slotSignature
    mode.refreshSlots = function(force)
        local values, available, disabled = { CURRENT_SLOT }, {}, {}
        for _, entry in ipairs(slotEntries(mode)) do table.insert(values, entry.id); available[entry.id] = true end
        if settings.slot ~= "" and not available[settings.slot] then table.insert(values, settings.slot); disabled[settings.slot] = true end
        local nextSignature = table.concat(values, "\n") .. tostring(disabled[settings.slot] == true)
        if mode.slotControl and (force or slotSignature ~= nextSignature) then
            local wasUpdating = mode.uiUpdating; mode.uiUpdating = true
            local ok, err = pcall(function()
                mode.slotControl:SetValues(values)
                mode.slotControl:SetDisabledOptions(disabled)
                mode.slotControl:SetValue(settings.slot ~= "" and settings.slot or CURRENT_SLOT)
            end)
            mode.uiUpdating = wasUpdating
            if not ok then error("Falha ao atualizar " .. prefix .. " Slot: " .. tostring(err)) end
        end
        slotSignature = nextSignature
        return values
    end
    mode.slotControl = section:AddDropdown({
        Name = prefix .. " Slot", Values = mode.refreshSlots(false), Default = settings.slot ~= "" and settings.slot or CURRENT_SLOT,
        Callback = function(value)
            if not ready or mode.uiUpdating then return end
            local working = activeRun or (controller.rejoining and controller.rejoinRun)
            if controller.preparing or (working and working.mode == mode) then mode.refreshSlots(true); notify("Diamond Store", "Pare a rodada antes de mudar o slot."); return end
            if value ~= CURRENT_SLOT then
                local found = false
                for _, entry in ipairs(slotEntries(mode)) do if entry.id == value then found = true end end
                if not found then mode.refreshSlots(true); return end
            end
            settings.slot, state.lastMode = value == CURRENT_SLOT and "" or value, mode.key
            saveState()
        end,
    })
    table.insert(controller.dropdowns, mode.slotControl)
    mode.refreshSlots(true)
    mode.limitControl = addInput(section, {
        Name = prefix .. " Spin Amount", Placeholder = "1 a 100", Default = tostring(settings.limit), Size = 150,
        Callback = function(value)
            if not ready or mode.uiUpdating then return end
            local text, number = trim(value), tonumber(value)
            mode.limitValid = text:match("^%d+$") ~= nil and number ~= nil and number >= 1 and number <= 100
            if mode.limitValid then settings.limit = number; saveState() end
        end,
    })
    mode.autoControl = section:AddToggle({
        Name = style and "Auto Spin Style" or "Auto Spin Abilities", Default = false,
        Callback = function(value)
            if not ready or mode.uiUpdating or not controller.alive then return end
            if value == true then startMode(mode) else stopMode(mode, false) end
            local running = (busy and activeRun and activeRun.mode == mode)
                or (controller.rejoining and controller.rejoinRun and controller.rejoinRun.mode == mode)
                or controller.requestedMode == mode.key or controller.autoMode == mode.key
            mode.setAutoState(running == true)
        end,
    })
    mode.setAutoState = function(value)
        local wasUpdating = mode.uiUpdating; mode.uiUpdating = true
        settings.enabled = value == true
        pcall(function() mode.autoControl:SetValue(value == true) end)
        mode.uiUpdating = wasUpdating
    end
    section:AddButton({ Name = "Atualizar " .. (style and "Styles" or "Abilities"), Callback = function()
        mode.refreshSlots(true)
        local count = refreshCatalog(true)
        if count == 0 and not busy and not controller.rejoining then controller.catalogRequested = mode.key end
        notify("Diamond Store", count .. " opcoes Secret / Ultra / Evo identificadas.")
    end })
    section:AddButton({ Name = "Parar " .. mode.plural, Callback = function() stopMode(mode, false) end })
    section:AddButton({ Name = "Rollback " .. mode.plural, Callback = function()
        if not ready or not controller.alive or busy or controller.rejoining or (controller.inFlight or 0) > 0 then notify("Diamond Store", "Aguarde a operacao atual terminar."); return end
        local manual = { mode = mode, catalog = getCatalog(mode), targetSet = {}, cancelled = false }
        for i = 1, 4 do
            local name = trim(settings.targets[i])
            if name ~= "" then
                manual.targetSet[norm(name)] = true
                local entry = manual.catalog[norm(name)]
                if entry then manual.targetSet[norm(entry.id)] = true end
            end
        end
        busy, activeRun = true, manual
        task.spawn(function()
            local ok, success, response = pcall(dataRollback, manual)
            if not manual.cancelled then notify("Diamond Store | Rollback", ok and success and response ~= false
                and "Chamada concluida. A devolucao depende do servidor." or "Nao foi possivel executar o rollback.", 7) end
            busy, activeRun = false, nil
        end)
    end })
end

buildModeTab(modes.style)
buildModeTab(modes.ability)


local configTab = Window:AddTab({ Name = "Configs", Icon = "gear" })
local webhookControl, webhookToggle
local configSection = configTab:AddSection({ Name = "CONFIGURACOES SALVAS", Position = "Center" })
local profileUiUpdating, configDraft = false, ""
local configPicker, autoLoadControl, keyControl
local function equalTables(a, b)
    if type(a) ~= type(b) then return false end
    if type(a) ~= "table" then return a == b end
    for key, value in pairs(a) do if not equalTables(value, b[key]) then return false end end
    for key in pairs(b) do if a[key] == nil then return false end end
    return true
end

local function writeProfiles(candidate)
    if type(writefile) ~= "function" or type(readfile) ~= "function" or type(isfile) ~= "function" then return false, "O executor nao oferece leitura e gravacao de arquivos." end
    local ok, err = pcall(function()
        local response = writefile(PROFILE_FILE, HttpService:JSONEncode(candidate))
        assert(response ~= false and isfile(PROFILE_FILE), "Gravacao recusada")
        assert(equalTables(candidate, HttpService:JSONDecode(readfile(PROFILE_FILE))), "Nao consegui confirmar o arquivo salvo")
    end)
    if not ok then return false, tostring(err) end
    profileStore = candidate
    return true
end

local function refreshProfileControls()
    local names = { NONE }
    for name in pairs(profileStore.profiles) do table.insert(names, name) end
    table.sort(names, function(a, b) if a == NONE then return true elseif b == NONE then return false end; return a:lower() < b:lower() end)
    profileUiUpdating = true
    if configPicker then configPicker:SetValues(names); configPicker:SetValue(profileStore.selected ~= "" and profileStore.selected or NONE) end
    if autoLoadControl then autoLoadControl:SetValue(profileStore.autoLoad) end
    profileUiUpdating = false
    return names
end

local function captureProfile()
    local profile = { style = defaults(), ability = defaults(), openUI = openKey(state.openUI), lastMode = state.lastMode,
        webhook = state.webhook, webhookEnabled = state.webhookEnabled }
    for _, key in ipairs({ "style", "ability" }) do
        local mode = modes[key]
        if not mode.limitValid then return nil, "Digite um limite inteiro de 1 a 100 antes de salvar." end
        loadMode(profile[key], mode.settings)
        for i = 1, 4 do
            if profile[key].targets[i] == "" then profile[key].targets[i] = mode.pendingTargets[i] or "" end
            profile[key].pendingTargets[i] = ""
        end
        profile[key].target = profile[key].targets[1]
    end
    return normalizeProfile(profile)
end

keyControl = configSection:AddKeybind({
    Name = "Open UI", Default = state.openUI, Mode = "Toggle", Blacklist = { "M1B", "M2B", "Unknown" },
    ChangedCallback = function(value)
        if not ready or profileUiUpdating then return end
        state.openUI = openKey(value)
        Window.Keybind = state.openUI
        saveState()
    end,
})
addInput(configSection, { Name = "Config Name", Placeholder = "Nome da nova configuracao", Default = "", Callback = function(value) configDraft = trim(value) end })
configPicker = configSection:AddDropdown({
    Name = "Select Config", Values = refreshProfileControls(), Default = profileStore.selected ~= "" and profileStore.selected or NONE,
    Search = true, AutoSelectFirst = false,
    Callback = function(value)
        if not ready or profileUiUpdating then return end
        if value ~= NONE and not profileStore.profiles[value] then return end
        local nextStore = copyTable(profileStore)
        nextStore.selected = value == NONE and "" or value
        if nextStore.selected == "" then nextStore.autoLoad = false end
        local ok, err = writeProfiles(nextStore)
        refreshProfileControls()
        if not ok then notify("Diamond Store | Configs", err, 7) end
    end,
})
table.insert(controller.dropdowns, configPicker)

configSection:AddButton({ Name = "Save Config", Callback = function()
    local name = profileName(configDraft)
    if not name then notify("Diamond Store | Configs", "Preencha Config Name com um nome de 1 a 64 caracteres."); return end
    local count = 0
    for existing in pairs(profileStore.profiles) do
        count = count + 1
        if existing:lower() == name:lower() then notify("Diamond Store | Configs", "Esse nome ja existe. Use Overwrite Config para atualizar."); return end
    end
    if count >= 50 then notify("Diamond Store | Configs", "Limite de 50 configuracoes atingido."); return end
    local profile, err = captureProfile()
    if not profile then notify("Diamond Store | Configs", err or "Configuracao invalida."); return end
    local nextStore = copyTable(profileStore)
    nextStore.profiles[name], nextStore.selected = profile, name
    local ok, message = writeProfiles(nextStore)
    refreshProfileControls()
    notify("Diamond Store | Configs", ok and ("Configuracao salva: " .. name) or message, 6)
end })

local function applyProfile(profile)
    local wasReady = ready; ready = false; profileUiUpdating = true
    controller.autoMode, controller.requestedMode = nil, nil
    pendingResumeCancelled = false
    local ok, err = pcall(function()
        for _, key in ipairs({ "style", "ability" }) do
            local mode, prefs = modes[key], profile[key]
            loadMode(mode.settings, prefs)
            mode.pendingTargets = {}
            for i = 1, 4 do mode.pendingTargets[i], mode.settings.targets[i] = prefs.targets[i] ~= "" and prefs.targets[i] or prefs.pendingTargets[i], "" end
            mode.settings.pendingTargets, mode.settings.target = mode.pendingTargets, ""
            mode.limitValid = true
            mode.spinControl:SetValue(prefs.spinType)
            mode.limitControl:SetValue(tostring(prefs.limit))
            mode.refreshSlots(true); mode.refreshCatalog(true); mode.setAutoState(false)
        end
        state.openUI, state.lastMode = profile.openUI, profile.lastMode
        Window.Keybind = state.openUI
        keyControl:SetValue(state.openUI)
        state.webhook, state.webhookEnabled = profile.webhook, profile.webhookEnabled
        webhookControl:SetValue(state.webhook); webhookToggle:SetValue(state.webhookEnabled)
        state.paused, state.resumeMode, state.resumeVersion, state.unfinished = false, "", "", nil
        state.autoStart = false
    end)
    ready, profileUiUpdating = wasReady, false
    if not ok then record("Falha ao carregar config: " .. tostring(err)); return false end
    if profileStore.autoLoad then
        controller.autoMode = profile[profile.lastMode].enabled and profile.lastMode
            or (profile.style.enabled and "style" or (profile.ability.enabled and "ability" or nil))
    end
    if controller.autoMode then modes[controller.autoMode].setAutoState(true); controller.maintenanceRequested = true end
    saveState()
    return true
end

configSection:AddButton({ Name = "Load Config", Callback = function()
    if busy or controller.preparing or controller.rejoining or (controller.inFlight or 0) > 0 then notify("Diamond Store | Configs", "Pare a rodada antes de carregar outra configuracao."); return end
    local profile = profileStore.profiles[profileStore.selected]
    if not profile then notify("Diamond Store | Configs", "Escolha uma configuracao em Select Config."); return end
    local ok = applyProfile(profile)
    notify("Diamond Store | Configs", ok and ("Configuracao carregada: " .. profileStore.selected
        .. (controller.autoMode and ". Auto Spin salvo ativado; iniciando." or ". Auto Spin aguardando ativacao manual.")) or "Nao consegui aplicar a configuracao.", 7)
end })

configSection:AddButton({ Name = "Overwrite Config", Callback = function()
    local name = profileStore.selected
    if not profileStore.profiles[name] then notify("Diamond Store | Configs", "Selecione a configuracao que deseja atualizar."); return end
    local profile, err = captureProfile()
    if not profile then notify("Diamond Store | Configs", err or "Configuracao invalida."); return end
    local nextStore = copyTable(profileStore); nextStore.profiles[name] = profile
    local ok, message = writeProfiles(nextStore)
    refreshProfileControls()
    notify("Diamond Store | Configs", ok and ("Configuracao atualizada: " .. name) or message, 6)
end })

autoLoadControl = configSection:AddToggle({
    Name = "Auto Load Config", Default = profileStore.autoLoad,
    Callback = function(value)
        if not ready or profileUiUpdating then return end
        if value == true and not profileStore.profiles[profileStore.selected] then refreshProfileControls(); notify("Diamond Store | Configs", "Salve e selecione uma configuracao primeiro."); return end
        local nextStore = copyTable(profileStore); nextStore.autoLoad = value == true
        local ok, err = writeProfiles(nextStore)
        refreshProfileControls()
        notify("Diamond Store | Configs", not ok and err or (nextStore.autoLoad
            and "Auto Load ligado. Ao executar o hub, carrega a config selecionada e so inicia o Auto Spin se foi salvo ativado."
            or "Auto Load desligado. A configuracao nao inicia o hub automaticamente."), 8)
    end,
})
configSection:AddParagraph({ Name = "Inicio automatico", RichText = false,
    Content = "Salve a config com Auto Spin ativado e ligue Auto Load Config. Uma rodada iniciada manualmente continua apos o relogin. Parar tudo cancela a retomada atual." })
refreshProfileControls()


local discordTab = configTab
local discordSection = discordTab:AddSection({ Name = "AVISOS DE ESTILOS E HABILIDADES", Position = "Center" })
webhookControl = addInput(discordSection, {
    Name = "URL do webhook", Placeholder = "https://discord.com/api/webhooks/...", Default = state.webhook,
    Flag = "shared_webhook",
    Callback = function(value)
        if not ready then return end
        state.webhook = trim(value)
        saveState()
        notify("Diamond Store | Discord", "Webhook salvo. Nao compartilhe a URL nem o arquivo de estado.")
    end,
})
webhookToggle = discordSection:AddToggle({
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

local diagnosticTab = configTab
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
        table.insert(lines, "Situacao: " .. operation .. " | HTTP POST: " .. (getRequestFunction() and "disponivel" or "indisponivel")
            .. " | Webhook: " .. (validWebhook(state.webhook) and "configurado" or "ausente/invalido"))
        table.insert(lines, "Ultimo evento: " .. tostring(diagnostics[#diagnostics] or "nenhum"))
        diagnosticReport:SetContent(table.concat(lines, "\n"))
        flushDiagnostics()
        notify("Diamond Store | Diagnostico", "Resultado atualizado nesta aba. Nenhum giro realizado.", 5)
    end,
})


configSection:AddButton({ Name = "Copiar diagnostico", Callback = function()
    local report = table.concat(diagnostics, "\n")
    print(report)
    local clipboard = Environment.setclipboard or sharedEnvironment.setclipboard
    local copied = type(clipboard) == "function" and pcall(clipboard, report)
    notify("Diamond Store", copied and "Diagnostico copiado." or "Diagnostico registrado no console.")
end })
configSection:AddButton({
    Name = "Parar tudo",
    Callback = function()
        pendingResumeCancelled = true
        state.stopGeneration = state.stopGeneration + 1
        state.resumeVersion = ""
        state.unfinished = nil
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
            .. "A retomada usa queue_on_teleport do executor ou AutoExec. Sem espera por devolucao de saldo ou lote pendente. Se o rollback falhar, os giros restantes podem ser gastos.", 12)
    end,
})

controller.autoMode = startupMode
if startupMode then modes[startupMode].setAutoState(true) end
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
                    mode.refreshSlots(false)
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
    notify("Diamond Store", "Auto Spin pronto. Marque ate quatro alvos Secret+ e escolha tipo, slot e limite. Configs permite salvar e carregar suas selecoes.", 9)
end)
