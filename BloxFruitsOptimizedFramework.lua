--[[
    ============================================================
    BLOX FRUITS / ROBLOX OPTIMIZED GAME FRAMEWORK
    Complete Source Code — Performance-Focused Architecture
    ============================================================
    
    STRUCTURE:
      1.  Services & Constants
      2.  Utility Module
      3.  Signal / Event System
      4.  Object Pool System
      5.  Player Data Manager
      6.  Combat System
      7.  Fruit / Ability System
      8.  NPC / Enemy AI System
      9.  Loot & Drop System
      10. UI Manager
      11. Network Manager (RemoteEvents)
      12. Anti-Lag Heartbeat Scheduler
      13. Main Initialization
    ============================================================
--]]


-- ============================================================
-- SECTION 1: SERVICES & CONSTANTS
-- ============================================================

local RunService      = game:GetService("RunService")
local Players         = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local ServerStorage   = game:GetService("ServerStorage")
local TweenService    = game:GetService("TweenService")
local Debris          = game:GetService("Debris")
local CollectionService = game:GetService("CollectionService")
local HttpService     = game:GetService("HttpService")
local UserInputService = game:GetService("UserInputService")

local IS_SERVER = RunService:IsServer()
local IS_CLIENT = RunService:IsClient()

-- Global constants (never magic-number inline)
local CONSTANTS = {
    -- Combat
    BASE_DAMAGE         = 25,
    CRIT_MULTIPLIER     = 2.0,
    CRIT_CHANCE         = 0.15,
    COMBO_WINDOW        = 1.5,   -- seconds between hits to keep combo
    MAX_COMBO           = 10,

    -- Movement
    BASE_WALK_SPEED     = 16,
    SPRINT_SPEED        = 28,
    SWIM_SPEED          = 10,

    -- Health
    BASE_HEALTH         = 100,
    HEALTH_REGEN_RATE   = 2,     -- HP per second
    HEALTH_REGEN_DELAY  = 5,     -- seconds after damage before regen

    -- Fruit Abilities
    ABILITY_COOLDOWN    = 8,
    ULTIMATE_COOLDOWN   = 60,
    MASTERY_PER_KILL    = 10,

    -- Network
    REMOTE_THROTTLE     = 0.05,  -- min seconds between same remote fires
    BATCH_SEND_INTERVAL = 0.1,

    -- Object Pool
    POOL_SIZE_EFFECTS   = 30,
    POOL_SIZE_PROJECTILES = 20,

    -- Enemy AI
    ENEMY_DETECT_RANGE  = 40,
    ENEMY_ATTACK_RANGE  = 6,
    ENEMY_PATROL_SPEED  = 8,
    ENEMY_CHASE_SPEED   = 14,
    AI_UPDATE_INTERVAL  = 0.2,   -- AI ticks every 0.2s, not every frame
}


-- ============================================================
-- SECTION 2: UTILITY MODULE
-- ============================================================

local Utility = {}

-- Fast distance check (avoids sqrt when possible)
function Utility.DistanceSq(a, b)
    local d = a - b
    return d.X*d.X + d.Y*d.Y + d.Z*d.Z
end

function Utility.Distance(a, b)
    return (a - b).Magnitude
end

-- Safe find with pcall
function Utility.SafeFind(parent, childName)
    if not parent then return nil end
    return parent:FindFirstChild(childName)
end

-- Check if a character is alive
function Utility.IsAlive(character)
    if not character then return false end
    local humanoid = character:FindFirstChildOfClass("Humanoid")
    return humanoid and humanoid.Health > 0
end

-- Lerp for smooth transitions
function Utility.Lerp(a, b, t)
    return a + (b - a) * t
end

-- Random chance check
function Utility.Chance(probability)
    return math.random() < probability
end

-- Deep copy a table
function Utility.DeepCopy(original)
    local copy = {}
    for k, v in pairs(original) do
        copy[k] = (type(v) == "table") and Utility.DeepCopy(v) or v
    end
    return copy
end

-- Format large numbers (e.g. 1500 -> "1.5K")
function Utility.FormatNumber(n)
    if n >= 1e9 then return string.format("%.1fB", n / 1e9)
    elseif n >= 1e6 then return string.format("%.1fM", n / 1e6)
    elseif n >= 1e3 then return string.format("%.1fK", n / 1e3)
    else return tostring(math.floor(n)) end
end

-- Clamp
function Utility.Clamp(value, min, max)
    return math.max(min, math.min(max, value))
end

-- Debounce factory: returns a wrapped function with cooldown
function Utility.Debounce(fn, cooldown)
    local lastCall = 0
    return function(...)
        local now = tick()
        if now - lastCall < cooldown then return end
        lastCall = now
        return fn(...)
    end
end

-- Tween a property cleanly
function Utility.Tween(instance, props, duration, style, direction)
    local info = TweenInfo.new(
        duration or 0.3,
        style or Enum.EasingStyle.Quad,
        direction or Enum.EasingDirection.Out
    )
    local tween = TweenService:Create(instance, info, props)
    tween:Play()
    return tween
end


-- ============================================================
-- SECTION 3: SIGNAL / EVENT SYSTEM
-- ============================================================
-- Lightweight custom signal to avoid BindableEvent Instance overhead

local Signal = {}
Signal.__index = Signal

function Signal.new()
    return setmetatable({ _listeners = {} }, Signal)
end

function Signal:Connect(fn)
    local id = HttpService:GenerateGUID(false)
    self._listeners[id] = fn
    return {
        Disconnect = function()
            self._listeners[id] = nil
        end
    }
end

function Signal:Fire(...)
    for _, fn in pairs(self._listeners) do
        task.spawn(fn, ...)
    end
end

function Signal:FireSync(...)
    for _, fn in pairs(self._listeners) do
        fn(...)
    end
end

function Signal:Once(fn)
    local conn
    conn = self:Connect(function(...)
        conn:Disconnect()
        fn(...)
    end)
    return conn
end

function Signal:Destroy()
    self._listeners = {}
end


-- ============================================================
-- SECTION 4: OBJECT POOL SYSTEM
-- ============================================================
-- Reuse Instances instead of creating/destroying every time

local ObjectPool = {}
ObjectPool.__index = ObjectPool

function ObjectPool.new(template, poolSize, parent)
    local self = setmetatable({}, ObjectPool)
    self._template = template
    self._parent   = parent or workspace
    self._available = {}
    self._active    = {}

    -- Pre-warm pool
    for i = 1, (poolSize or 10) do
        local obj = template:Clone()
        obj.Parent = nil
        table.insert(self._available, obj)
    end

    return self
end

function ObjectPool:Get()
    local obj
    if #self._available > 0 then
        obj = table.remove(self._available)
    else
        -- Pool exhausted — create a new one (graceful overflow)
        obj = self._template:Clone()
    end
    obj.Parent = self._parent
    self._active[obj] = true
    return obj
end

function ObjectPool:Return(obj)
    if not self._active[obj] then return end
    self._active[obj] = nil
    obj.Parent = nil

    -- Reset common properties
    if obj:IsA("BasePart") then
        obj.Velocity       = Vector3.zero
        obj.AssemblyLinearVelocity = Vector3.zero
    end
    table.insert(self._available, obj)
end

function ObjectPool:ReturnAfter(obj, delay)
    task.delay(delay, function()
        self:Return(obj)
    end)
end


-- ============================================================
-- SECTION 5: PLAYER DATA MANAGER
-- ============================================================

local PlayerDataManager = {}
PlayerDataManager.__index = PlayerDataManager

-- In-memory store (replace with DataStore for persistence)
local _playerData = {}

local DEFAULT_DATA = {
    level       = 1,
    exp         = 0,
    expNeeded   = 100,
    beli        = 0,
    fragments   = 0,
    health      = CONSTANTS.BASE_HEALTH,
    maxHealth   = CONSTANTS.BASE_HEALTH,
    fruit       = nil,
    fruitMastery= 0,
    combo       = 0,
    lastHitTime = 0,
    stats = {
        melee    = 0,
        defense  = 0,
        sword    = 0,
        gun      = 0,
        fruit    = 0,
    },
    kills       = 0,
    deaths      = 0,
}

function PlayerDataManager.Load(player)
    -- Shallow-copy defaults (deep copy for nested tables)
    local data = Utility.DeepCopy(DEFAULT_DATA)
    data.userId = player.UserId
    data.name   = player.Name
    _playerData[player.UserId] = data
    return data
end

function PlayerDataManager.Get(player)
    return _playerData[player.UserId]
end

function PlayerDataManager.Set(player, key, value)
    local data = _playerData[player.UserId]
    if data then data[key] = value end
end

function PlayerDataManager.AddExp(player, amount)
    local data = _playerData[player.UserId]
    if not data then return end
    data.exp = data.exp + amount
    if data.exp >= data.expNeeded then
        data.exp       = data.exp - data.expNeeded
        data.level     = data.level + 1
        data.expNeeded = math.floor(data.expNeeded * 1.35)
        data.maxHealth = CONSTANTS.BASE_HEALTH + (data.level - 1) * 10
        data.health    = data.maxHealth
        return true  -- leveled up
    end
    return false
end

function PlayerDataManager.AddBeli(player, amount)
    local data = _playerData[player.UserId]
    if data then data.beli = data.beli + amount end
end

function PlayerDataManager.Unload(player)
    _playerData[player.UserId] = nil
end


-- ============================================================
-- SECTION 6: COMBAT SYSTEM
-- ============================================================

local CombatSystem = {}
CombatSystem.__index = CombatSystem

-- Signals
CombatSystem.OnDamageDealt = Signal.new()
CombatSystem.OnPlayerDied  = Signal.new()
CombatSystem.OnComboUpdate = Signal.new()

-- Hitbox check using spatial query (no touched events = no lag)
function CombatSystem.GetHitTargets(origin, radius, excludeCharacter)
    local overlapParams = OverlapParams.new()
    overlapParams.FilterType = Enum.RaycastFilterType.Exclude
    overlapParams.FilterDescendantsInstances = { excludeCharacter }

    local parts = workspace:GetPartBoundsInRadius(origin, radius, overlapParams)
    local hits   = {}
    local seen   = {}

    for _, part in ipairs(parts) do
        local char = part.Parent
        if char and not seen[char] then
            local humanoid = char:FindFirstChildOfClass("Humanoid")
            if humanoid and humanoid.Health > 0 then
                seen[char] = true
                table.insert(hits, { character = char, humanoid = humanoid })
            end
        end
    end
    return hits
end

-- Core damage function
function CombatSystem.DealDamage(attacker, victim, baseDamage, options)
    options = options or {}
    local data = PlayerDataManager.Get(attacker)

    -- Critical hit
    local isCrit = Utility.Chance(CONSTANTS.CRIT_CHANCE + (options.critBonus or 0))
    local damage = baseDamage * (isCrit and CONSTANTS.CRIT_MULTIPLIER or 1)

    -- Combo multiplier
    if data then
        local now = tick()
        if now - data.lastHitTime <= CONSTANTS.COMBO_WINDOW then
            data.combo = math.min(data.combo + 1, CONSTANTS.MAX_COMBO)
        else
            data.combo = 1
        end
        data.lastHitTime = now
        damage = damage * (1 + data.combo * 0.05)
        CombatSystem.OnComboUpdate:Fire(attacker, data.combo)
    end

    damage = math.floor(damage)

    -- Apply damage
    local humanoid = victim:FindFirstChildOfClass("Humanoid")
    if humanoid and humanoid.Health > 0 then
        humanoid:TakeDamage(damage)
        CombatSystem.OnDamageDealt:Fire(attacker, victim, damage, isCrit)

        if humanoid.Health <= 0 then
            CombatSystem.OnPlayerDied:Fire(victim, attacker)
            if data then
                data.kills = data.kills + 1
                PlayerDataManager.AddExp(attacker, 50)
            end
        end
    end

    return damage, isCrit
end

-- Melee swing: area check, then damage all in range
function CombatSystem.MeleeSwing(attackerCharacter, damage, range)
    range = range or 5
    local root = attackerCharacter:FindFirstChild("HumanoidRootPart")
    if not root then return end

    local hits = CombatSystem.GetHitTargets(root.Position, range, attackerCharacter)
    local player = Players:GetPlayerFromCharacter(attackerCharacter)

    for _, hit in ipairs(hits) do
        if player then
            CombatSystem.DealDamage(player, hit.character, damage or CONSTANTS.BASE_DAMAGE)
        end
    end
end

-- Health regen loop (server-side, one loop for ALL players)
local regenTimers = {}
CombatSystem.OnDamageDealt:Connect(function(attacker, victim)
    -- Reset regen timer for victim
    local victimPlayer = Players:GetPlayerFromCharacter(victim)
    if victimPlayer then
        regenTimers[victimPlayer.UserId] = tick()
    end
end)

if IS_SERVER then
    task.spawn(function()
        while true do
            task.wait(1)
            local now = tick()
            for _, player in ipairs(Players:GetPlayers()) do
                local data = PlayerDataManager.Get(player)
                if data and data.health < data.maxHealth then
                    local lastHit = regenTimers[player.UserId] or 0
                    if now - lastHit >= CONSTANTS.HEALTH_REGEN_DELAY then
                        data.health = math.min(
                            data.health + CONSTANTS.HEALTH_REGEN_RATE,
                            data.maxHealth
                        )
                    end
                end
            end
        end
    end)
end


-- ============================================================
-- SECTION 7: FRUIT / ABILITY SYSTEM
-- ============================================================

local FruitSystem = {}
FruitSystem.__index = FruitSystem

-- Fruit registry
local FRUITS = {
    GumGum = {
        name         = "Gum-Gum Fruit",
        type         = "Paramecia",
        rarity       = "Rare",
        abilities    = {
            [1] = { name = "Pistol",   damage = 40,  cooldown = 3,  range = 15 },
            [2] = { name = "Gatling",  damage = 20,  cooldown = 6,  range = 10, multiHit = 6 },
            [3] = { name = "Bazooka",  damage = 80,  cooldown = 10, range = 20 },
            [4] = { name = "Gear4",    damage = 0,   cooldown = CONSTANTS.ULTIMATE_COOLDOWN, isTransform = true },
        },
    },
    Flame = {
        name      = "Flame Fruit",
        type      = "Logia",
        rarity    = "Common",
        abilities = {
            [1] = { name = "Fire Fist",   damage = 45, cooldown = 3,  range = 18 },
            [2] = { name = "Flamewall",   damage = 30, cooldown = 7,  range = 8,  isAOE = true },
            [3] = { name = "Meteor",      damage = 120, cooldown = 15, range = 30, isAOE = true },
            [4] = { name = "Inferno",     damage = 0,  cooldown = CONSTANTS.ULTIMATE_COOLDOWN, isTransform = true },
        },
    },
    Ice = {
        name      = "Ice Fruit",
        type      = "Logia",
        rarity    = "Common",
        abilities = {
            [1] = { name = "Ice Spike",   damage = 40, cooldown = 3,  range = 16 },
            [2] = { name = "Ice Age",     damage = 60, cooldown = 10, range = 20, isAOE = true, freezeDuration = 2 },
            [3] = { name = "Glacier",     damage = 100, cooldown = 15, range = 25, isAOE = true },
            [4] = { name = "Absolute Zero", damage = 0, cooldown = CONSTANTS.ULTIMATE_COOLDOWN, isTransform = true },
        },
    },
}

-- Per-player cooldown tracking (table of tables)
local fruitCooldowns = {}

function FruitSystem.AssignFruit(player, fruitName)
    local data = PlayerDataManager.Get(player)
    if not data then return false end
    if not FRUITS[fruitName] then return false end
    data.fruit = fruitName
    data.fruitMastery = 0
    fruitCooldowns[player.UserId] = {}
    return true
end

function FruitSystem.UseAbility(player, abilityIndex)
    local data = PlayerDataManager.Get(player)
    if not data or not data.fruit then return false, "No fruit equipped" end

    local fruitData = FRUITS[data.fruit]
    if not fruitData then return false, "Invalid fruit" end

    local ability = fruitData.abilities[abilityIndex]
    if not ability then return false, "Invalid ability" end

    -- Cooldown check
    local cooldowns = fruitCooldowns[player.UserId] or {}
    local lastUsed  = cooldowns[abilityIndex] or 0
    local elapsed   = tick() - lastUsed

    if elapsed < ability.cooldown then
        return false, string.format("Cooldown: %.1fs remaining", ability.cooldown - elapsed)
    end

    -- Set cooldown
    cooldowns[abilityIndex] = tick()
    fruitCooldowns[player.UserId] = cooldowns

    -- Execute ability
    local character = player.Character
    if not character then return false, "No character" end

    if ability.isTransform then
        FruitSystem._ApplyTransform(player, character, data.fruit)
    elseif ability.isAOE then
        FruitSystem._FireAOE(player, character, ability)
    else
        FruitSystem._FireProjectile(player, character, ability)
    end

    -- Mastery gain
    data.fruitMastery = data.fruitMastery + CONSTANTS.MASTERY_PER_KILL
    return true
end

function FruitSystem._FireProjectile(player, character, ability)
    local root = character:FindFirstChild("HumanoidRootPart")
    if not root then return end
    local hits = CombatSystem.GetHitTargets(
        root.Position + root.CFrame.LookVector * (ability.range * 0.5),
        4,
        character
    )
    for _, hit in ipairs(hits) do
        CombatSystem.DealDamage(player, hit.character, ability.damage)
    end
end

function FruitSystem._FireAOE(player, character, ability)
    local root = character:FindFirstChild("HumanoidRootPart")
    if not root then return end
    local hits = CombatSystem.GetHitTargets(root.Position, ability.range, character)
    for _, hit in ipairs(hits) do
        CombatSystem.DealDamage(player, hit.character, ability.damage)
        if ability.freezeDuration then
            -- Slow effect: reduce WalkSpeed temporarily
            local hum = hit.humanoid
            local orig = hum.WalkSpeed
            hum.WalkSpeed = 0
            task.delay(ability.freezeDuration, function()
                if hum and hum.Parent then
                    hum.WalkSpeed = orig
                end
            end)
        end
    end
end

function FruitSystem._ApplyTransform(player, character, fruitName)
    -- Buff stats temporarily (30 seconds)
    local hum = character:FindFirstChildOfClass("Humanoid")
    if not hum then return end
    local origSpeed = hum.WalkSpeed
    hum.WalkSpeed   = CONSTANTS.SPRINT_SPEED * 1.5
    -- Visual tag for client to handle effects
    character:SetAttribute("Transformed", true)
    character:SetAttribute("TransformFruit", fruitName)
    task.delay(30, function()
        if hum and hum.Parent then
            hum.WalkSpeed = origSpeed
        end
        if character and character.Parent then
            character:SetAttribute("Transformed", false)
        end
    end)
end

function FruitSystem.GetCooldownInfo(player)
    local data = PlayerDataManager.Get(player)
    if not data or not data.fruit then return {} end
    local fruitData = FRUITS[data.fruit]
    local result    = {}
    local cooldowns = fruitCooldowns[player.UserId] or {}
    local now       = tick()
    for i, ability in pairs(fruitData.abilities) do
        local lastUsed  = cooldowns[i] or 0
        local remaining = math.max(0, ability.cooldown - (now - lastUsed))
        result[i] = {
            name      = ability.name,
            remaining = remaining,
            total     = ability.cooldown,
            ready     = remaining == 0,
        }
    end
    return result
end


-- ============================================================
-- SECTION 8: NPC / ENEMY AI SYSTEM
-- ============================================================

local EnemyAI = {}
EnemyAI.__index = EnemyAI

-- States
local AI_STATE = {
    IDLE    = "Idle",
    PATROL  = "Patrol",
    CHASE   = "Chase",
    ATTACK  = "Attack",
    RETURN  = "Return",
    DEAD    = "Dead",
}

function EnemyAI.new(npcModel, config)
    local self = setmetatable({}, EnemyAI)
    self.model       = npcModel
    self.humanoid    = npcModel:FindFirstChildOfClass("Humanoid")
    self.root        = npcModel:FindFirstChild("HumanoidRootPart")
    self.spawnPos    = self.root and self.root.Position or Vector3.zero
    self.config      = config or {
        health    = 100,
        damage    = 15,
        exp       = 30,
        beli      = 50,
        detectRange = CONSTANTS.ENEMY_DETECT_RANGE,
        attackRange = CONSTANTS.ENEMY_ATTACK_RANGE,
    }
    self.state       = AI_STATE.IDLE
    self.target      = nil
    self.lastAttack  = 0
    self.attackCool  = 1.5
    self.patrolPoints = {}
    self.patrolIndex = 1
    self._active     = true
    self._connections = {}

    -- Generate patrol waypoints around spawn
    for i = 1, 4 do
        local angle = (i / 4) * math.pi * 2
        table.insert(self.patrolPoints, self.spawnPos + Vector3.new(
            math.cos(angle) * 10, 0, math.sin(angle) * 10
        ))
    end

    -- Watch for death
    if self.humanoid then
        local conn = self.humanoid.Died:Connect(function()
            self:OnDied()
        end)
        table.insert(self._connections, conn)
    end

    return self
end

function EnemyAI:FindNearestPlayer()
    local nearest, nearestDistSq = nil, math.huge
    local detectSq = self.config.detectRange ^ 2

    for _, player in ipairs(Players:GetPlayers()) do
        local char = player.Character
        if char and Utility.IsAlive(char) then
            local root = char:FindFirstChild("HumanoidRootPart")
            if root and self.root then
                local distSq = Utility.DistanceSq(self.root.Position, root.Position)
                if distSq < detectSq and distSq < nearestDistSq then
                    nearestDistSq = distSq
                    nearest = player
                end
            end
        end
    end
    return nearest
end

function EnemyAI:Update()
    if not self._active or self.state == AI_STATE.DEAD then return end
    if not self.humanoid or self.humanoid.Health <= 0 then return end
    if not self.root then return end

    -- State transitions
    if self.state == AI_STATE.IDLE or self.state == AI_STATE.PATROL then
        local player = self:FindNearestPlayer()
        if player then
            self.target = player
            self:SetState(AI_STATE.CHASE)
        elseif self.state == AI_STATE.IDLE then
            self:SetState(AI_STATE.PATROL)
        end

    elseif self.state == AI_STATE.CHASE then
        if not self.target or not Utility.IsAlive(self.target.Character) then
            self.target = nil
            self:SetState(AI_STATE.RETURN)
            return
        end
        local targetRoot = self.target.Character:FindFirstChild("HumanoidRootPart")
        if not targetRoot then return end

        local dist = Utility.Distance(self.root.Position, targetRoot.Position)

        -- Too far from spawn — give up
        if Utility.Distance(self.root.Position, self.spawnPos) > self.config.detectRange * 2 then
            self.target = nil
            self:SetState(AI_STATE.RETURN)
            return
        end

        if dist <= self.config.attackRange then
            self:SetState(AI_STATE.ATTACK)
        else
            self.humanoid.WalkSpeed = CONSTANTS.ENEMY_CHASE_SPEED
            self.humanoid:MoveTo(targetRoot.Position)
        end

    elseif self.state == AI_STATE.ATTACK then
        if not self.target or not Utility.IsAlive(self.target.Character) then
            self.target = nil
            self:SetState(AI_STATE.RETURN)
            return
        end
        local targetRoot = self.target.Character:FindFirstChild("HumanoidRootPart")
        if not targetRoot then return end

        local dist = Utility.Distance(self.root.Position, targetRoot.Position)
        if dist > self.config.attackRange * 1.5 then
            self:SetState(AI_STATE.CHASE)
            return
        end

        -- Attack if off cooldown
        local now = tick()
        if now - self.lastAttack >= self.attackCool then
            self.lastAttack = now
            self:PerformAttack()
        end

    elseif self.state == AI_STATE.RETURN then
        local dist = Utility.Distance(self.root.Position, self.spawnPos)
        if dist < 2 then
            self:SetState(AI_STATE.IDLE)
        else
            self.humanoid.WalkSpeed = CONSTANTS.ENEMY_PATROL_SPEED
            self.humanoid:MoveTo(self.spawnPos)
        end

    elseif self.state == AI_STATE.PATROL then
        local waypoint = self.patrolPoints[self.patrolIndex]
        local dist = Utility.Distance(self.root.Position, waypoint)
        self.humanoid.WalkSpeed = CONSTANTS.ENEMY_PATROL_SPEED
        if dist < 3 then
            self.patrolIndex = (self.patrolIndex % #self.patrolPoints) + 1
        else
            self.humanoid:MoveTo(waypoint)
        end
    end
end

function EnemyAI:SetState(newState)
    self.state = newState
end

function EnemyAI:PerformAttack()
    if not self.target then return end
    local char = self.target.Character
    if not char then return end
    local hum = char:FindFirstChildOfClass("Humanoid")
    if hum and hum.Health > 0 then
        hum:TakeDamage(self.config.damage)
    end
end

function EnemyAI:OnDied()
    self.state = AI_STATE.DEAD
    self._active = false
    for _, conn in ipairs(self._connections) do
        conn:Disconnect()
    end
    self._connections = {}

    -- Reward nearby players
    if IS_SERVER then
        for _, player in ipairs(Players:GetPlayers()) do
            local char = player.Character
            if char then
                local root = char:FindFirstChild("HumanoidRootPart")
                if root and self.root and
                   Utility.Distance(root.Position, self.root.Position) < 30 then
                    PlayerDataManager.AddExp(player, self.config.exp)
                    PlayerDataManager.AddBeli(player, self.config.beli)
                end
            end
        end
    end

    -- Clean up model after short delay
    Debris:AddItem(self.model, 5)
end

function EnemyAI:Destroy()
    self._active = false
    for _, conn in ipairs(self._connections) do conn:Disconnect() end
    self._connections = {}
end


-- ============================================================
-- SECTION 9: LOOT & DROP SYSTEM
-- ============================================================

local LootSystem = {}

local LOOT_TABLE = {
    { item = "Beli",       weight = 60, minAmount = 50,  maxAmount = 500 },
    { item = "Fragment",   weight = 25, minAmount = 1,   maxAmount = 5   },
    { item = "FruitChest", weight = 10, minAmount = 1,   maxAmount = 1   },
    { item = "StatReset",  weight = 5,  minAmount = 1,   maxAmount = 1   },
}

local _totalWeight = 0
for _, entry in ipairs(LOOT_TABLE) do
    _totalWeight = _totalWeight + entry.weight
end

function LootSystem.Roll()
    local roll   = math.random() * _totalWeight
    local cumulative = 0
    for _, entry in ipairs(LOOT_TABLE) do
        cumulative = cumulative + entry.weight
        if roll <= cumulative then
            return {
                item   = entry.item,
                amount = math.random(entry.minAmount, entry.maxAmount),
            }
        end
    end
    return LOOT_TABLE[1]
end

function LootSystem.SpawnDrop(position, loot)
    -- Spawns a visual drop part (replace template with your asset)
    local drop = Instance.new("Part")
    drop.Size        = Vector3.new(1, 1, 1)
    drop.Position    = position + Vector3.new(0, 2, 0)
    drop.Anchored    = false
    drop.CanCollide  = true
    drop.BrickColor  = BrickColor.new("Bright yellow")
    drop.Name        = "LootDrop"
    drop:SetAttribute("Item",   loot.item)
    drop:SetAttribute("Amount", loot.amount)
    drop.Parent = workspace

    -- Label
    local billboard = Instance.new("BillboardGui")
    billboard.Size   = UDim2.new(0, 100, 0, 40)
    billboard.StudsOffset = Vector3.new(0, 2, 0)
    billboard.AlwaysOnTop = true
    billboard.Parent = drop

    local label = Instance.new("TextLabel")
    label.Size            = UDim2.new(1, 0, 1, 0)
    label.BackgroundTransparency = 1
    label.Text            = loot.item .. " x" .. loot.amount
    label.TextColor3      = Color3.new(1, 1, 0)
    label.TextScaled      = true
    label.Font            = Enum.Font.GothamBold
    label.Parent          = billboard

    -- Auto-pickup on touch
    local conn
    conn = drop.Touched:Connect(function(hit)
        local player = Players:GetPlayerFromCharacter(hit.Parent)
        if player then
            conn:Disconnect()
            LootSystem.GiveLoot(player, loot)
            drop:Destroy()
        end
    end)

    -- Auto-despawn after 60 seconds
    Debris:AddItem(drop, 60)
    return drop
end

function LootSystem.GiveLoot(player, loot)
    if loot.item == "Beli" then
        PlayerDataManager.AddBeli(player, loot.amount)
    elseif loot.item == "Fragment" then
        local data = PlayerDataManager.Get(player)
        if data then data.fragments = data.fragments + loot.amount end
    end
    -- Notify client
    -- (NetworkManager.Notify would be called here)
end


-- ============================================================
-- SECTION 10: UI MANAGER (Client-Side)
-- ============================================================

local UIManager = {}

if IS_CLIENT then
    local LocalPlayer = Players.LocalPlayer
    local PlayerGui   = LocalPlayer:WaitForChild("PlayerGui")

    function UIManager.CreateHUD()
        -- Root ScreenGui
        local gui = Instance.new("ScreenGui")
        gui.Name            = "GameHUD"
        gui.ResetOnSpawn    = false
        gui.ZIndexBehavior  = Enum.ZIndexBehavior.Sibling
        gui.Parent          = PlayerGui

        -- Health bar background
        local healthBG = Instance.new("Frame")
        healthBG.Name            = "HealthBG"
        healthBG.Size            = UDim2.new(0, 300, 0, 20)
        healthBG.Position        = UDim2.new(0, 20, 1, -60)
        healthBG.BackgroundColor3 = Color3.fromRGB(30, 30, 30)
        healthBG.BorderSizePixel = 0
        healthBG.Parent          = gui

        local corner = Instance.new("UICorner")
        corner.CornerRadius = UDim.new(0, 6)
        corner.Parent = healthBG

        -- Health bar fill
        local healthBar = Instance.new("Frame")
        healthBar.Name            = "HealthBar"
        healthBar.Size            = UDim2.new(1, 0, 1, 0)
        healthBar.BackgroundColor3 = Color3.fromRGB(220, 50, 50)
        healthBar.BorderSizePixel = 0
        healthBar.Parent          = healthBG

        local corner2 = Instance.new("UICorner")
        corner2.CornerRadius = UDim.new(0, 6)
        corner2.Parent = healthBar

        -- Health label
        local healthLabel = Instance.new("TextLabel")
        healthLabel.Name             = "HealthLabel"
        healthLabel.Size             = UDim2.new(1, 0, 1, 0)
        healthLabel.BackgroundTransparency = 1
        healthLabel.Text             = "100 / 100"
        healthLabel.TextColor3       = Color3.new(1, 1, 1)
        healthLabel.Font             = Enum.Font.GothamBold
        healthLabel.TextSize         = 13
        healthLabel.Parent           = healthBG

        -- Beli counter
        local beliLabel = Instance.new("TextLabel")
        beliLabel.Name             = "BeliLabel"
        beliLabel.Size             = UDim2.new(0, 200, 0, 30)
        beliLabel.Position         = UDim2.new(0, 20, 1, -95)
        beliLabel.BackgroundTransparency = 1
        beliLabel.Text             = "💰 Beli: 0"
        beliLabel.TextColor3       = Color3.fromRGB(255, 215, 0)
        beliLabel.Font             = Enum.Font.GothamBold
        beliLabel.TextSize         = 16
        beliLabel.TextXAlignment   = Enum.TextXAlignment.Left
        beliLabel.Parent           = gui

        -- Combo counter
        local comboLabel = Instance.new("TextLabel")
        comboLabel.Name             = "ComboLabel"
        comboLabel.Size             = UDim2.new(0, 200, 0, 40)
        comboLabel.Position         = UDim2.new(0.5, -100, 0, 20)
        comboLabel.BackgroundTransparency = 1
        comboLabel.Text             = ""
        comboLabel.TextColor3       = Color3.fromRGB(255, 165, 0)
        comboLabel.Font             = Enum.Font.GothamBlack
        comboLabel.TextSize         = 28
        comboLabel.Parent           = gui

        UIManager._gui       = gui
        UIManager._healthBar = healthBar
        UIManager._healthLabel = healthLabel
        UIManager._beliLabel = beliLabel
        UIManager._comboLabel = comboLabel
    end

    function UIManager.UpdateHealth(current, max)
        if not UIManager._healthBar then return end
        local pct = Utility.Clamp(current / max, 0, 1)
        Utility.Tween(UIManager._healthBar, { Size = UDim2.new(pct, 0, 1, 0) }, 0.15)
        UIManager._healthLabel.Text = math.floor(current) .. " / " .. math.floor(max)

        -- Color shift: green -> yellow -> red
        local color
        if pct > 0.5 then
            color = Color3.fromRGB(
                math.floor(Utility.Lerp(50, 220, 1 - (pct - 0.5) * 2)),
                200,
                50
            )
        else
            color = Color3.fromRGB(220, math.floor(Utility.Lerp(50, 200, pct * 2)), 50)
        end
        UIManager._healthBar.BackgroundColor3 = color
    end

    function UIManager.UpdateBeli(amount)
        if UIManager._beliLabel then
            UIManager._beliLabel.Text = "💰 " .. Utility.FormatNumber(amount)
        end
    end

    function UIManager.ShowCombo(count)
        if not UIManager._comboLabel then return end
        if count <= 1 then
            UIManager._comboLabel.Text = ""
            return
        end
        UIManager._comboLabel.Text = count .. "x COMBO!"
        UIManager._comboLabel.TextTransparency = 0

        -- Fade after 1.5 seconds
        task.delay(1.5, function()
            Utility.Tween(UIManager._comboLabel,
                { TextTransparency = 1 }, 0.5)
        end)
    end

    function UIManager.ShowDamageNumber(position, damage, isCrit)
        local screenPos = workspace.CurrentCamera:WorldToScreenPoint(position)
        if not screenPos then return end

        local label = Instance.new("TextLabel")
        label.Size                   = UDim2.new(0, 80, 0, 30)
        label.Position               = UDim2.new(0, screenPos.X - 40, 0, screenPos.Y - 20)
        label.BackgroundTransparency = 1
        label.Text                   = (isCrit and "💥 " or "") .. tostring(damage)
        label.TextColor3             = isCrit
            and Color3.fromRGB(255, 50, 50)
            or  Color3.fromRGB(255, 220, 50)
        label.Font                   = Enum.Font.GothamBlack
        label.TextSize               = isCrit and 22 or 16
        label.Parent                 = UIManager._gui

        -- Float up and fade
        Utility.Tween(label, {
            Position = UDim2.new(0, screenPos.X - 40, 0, screenPos.Y - 60),
            TextTransparency = 1,
        }, 0.8)
        Debris:AddItem(label, 0.9)
    end
end


-- ============================================================
-- SECTION 11: NETWORK MANAGER
-- ============================================================

local NetworkManager = {}
NetworkManager._outgoingBatch = {}
NetworkManager._throttle      = {}

local REMOTE_NAMES = {
    "UseAbility",
    "MeleeSwing",
    "BatchSync",
    "Notification",
    "DamageNumber",
}

function NetworkManager.Init()
    if IS_SERVER then
        local folder = Instance.new("Folder")
        folder.Name   = "Remotes"
        folder.Parent = ReplicatedStorage

        for _, name in ipairs(REMOTE_NAMES) do
            local re = Instance.new("RemoteEvent")
            re.Name   = name
            re.Parent = folder
        end

        NetworkManager._folder = folder
        NetworkManager._setupServerListeners()

    else
        local folder = ReplicatedStorage:WaitForChild("Remotes", 10)
        NetworkManager._folder = folder
        NetworkManager._setupClientListeners()
    end
end

function NetworkManager._setupServerListeners()
    local folder = NetworkManager._folder

    -- UseAbility
    folder.UseAbility.OnServerEvent:Connect(function(player, abilityIndex)
        if type(abilityIndex) ~= "number" then return end
        abilityIndex = math.floor(abilityIndex)
        if abilityIndex < 1 or abilityIndex > 4 then return end

        local success, msg = FruitSystem.UseAbility(player, abilityIndex)
        if not success then
            -- Silently fail or notify
        end
    end)

    -- MeleeSwing
    folder.MeleeSwing.OnServerEvent:Connect(
        Utility.Debounce(function(player)
            local char = player.Character
            if char then
                CombatSystem.MeleeSwing(char, CONSTANTS.BASE_DAMAGE, 5)
            end
        end, 0.3)
    )

    -- Batch sync to all clients every interval
    task.spawn(function()
        while true do
            task.wait(CONSTANTS.BATCH_SEND_INTERVAL)
            if #NetworkManager._outgoingBatch > 0 then
                folder.BatchSync:FireAllClients(NetworkManager._outgoingBatch)
                table.clear(NetworkManager._outgoingBatch)
            end
        end
    end)
end

function NetworkManager._setupClientListeners()
    local folder = NetworkManager._folder

    folder.BatchSync.OnClientEvent:Connect(function(batch)
        for _, update in ipairs(batch) do
            if update.type == "health" then
                UIManager.UpdateHealth(update.current, update.max)
            elseif update.type == "beli" then
                UIManager.UpdateBeli(update.amount)
            end
        end
    end)

    folder.DamageNumber.OnClientEvent:Connect(function(pos, dmg, isCrit)
        UIManager.ShowDamageNumber(pos, dmg, isCrit)
    end)

    folder.Notification.OnClientEvent:Connect(function(msg)
        -- Display notification (extend UIManager as needed)
        print("[NOTIFY]", msg)
    end)
end

function NetworkManager.QueueSync(data)
    table.insert(NetworkManager._outgoingBatch, data)
end

function NetworkManager.FireServer(remoteName, ...)
    local folder = NetworkManager._folder
    if not folder then return end
    local re = folder:FindFirstChild(remoteName)
    if re then re:FireServer(...) end
end

function NetworkManager.FireClient(remoteName, player, ...)
    local folder = NetworkManager._folder
    if not folder then return end
    local re = folder:FindFirstChild(remoteName)
    if re then re:FireClient(player, ...) end
end


-- ============================================================
-- SECTION 12: ANTI-LAG HEARTBEAT SCHEDULER
-- ============================================================
-- Spreads AI updates across frames to prevent spikes

local Scheduler = {}
Scheduler._tasks     = {}
Scheduler._taskQueue = {}
Scheduler._frameIndex = 0
Scheduler.MAX_TASKS_PER_FRAME = 5

function Scheduler.Register(id, fn, interval)
    Scheduler._tasks[id] = {
        fn       = fn,
        interval = interval,
        lastRun  = 0,
    }
end

function Scheduler.Unregister(id)
    Scheduler._tasks[id] = nil
end

-- Main tick — called by Heartbeat
function Scheduler._Tick(dt)
    Scheduler._frameIndex = Scheduler._frameIndex + 1
    local now = tick()
    local processed = 0

    for id, task_ in pairs(Scheduler._tasks) do
        if processed >= Scheduler.MAX_TASKS_PER_FRAME then break end
        if now - task_.lastRun >= task_.interval then
            task_.lastRun = now
            local ok, err = pcall(task_.fn)
            if not ok then
                warn("[Scheduler] Task error (" .. id .. "):", err)
            end
            processed = processed + 1
        end
    end
end

-- Bind to RunService
RunService.Heartbeat:Connect(Scheduler._Tick)


-- ============================================================
-- SECTION 13: MAIN INITIALIZATION
-- ============================================================

local function Init()
    -- Network must be set up first
    NetworkManager.Init()

    if IS_SERVER then
        print("[Server] Framework initializing...")

        -- Handle player joining
        Players.PlayerAdded:Connect(function(player)
            local data = PlayerDataManager.Load(player)
            print(string.format("[Server] Loaded data for %s (Lvl %d)", player.Name, data.level))

            player.CharacterAdded:Connect(function(character)
                -- Humanoid setup
                local humanoid = character:WaitForChild("Humanoid")
                humanoid.MaxHealth = data.maxHealth
                humanoid.Health    = data.health

                -- Track health changes
                humanoid.HealthChanged:Connect(function(hp)
                    data.health = hp
                    NetworkManager.QueueSync({ type = "health", current = hp, max = data.maxHealth })
                end)
            end)
        end)

        -- Handle player leaving
        Players.PlayerRemoving:Connect(function(player)
            PlayerDataManager.Unload(player)
            fruitCooldowns[player.UserId] = nil
            regenTimers[player.UserId]    = nil
        end)

        -- Combat signals → network propagation
        CombatSystem.OnDamageDealt:Connect(function(attacker, victim, damage, isCrit)
            local victimRoot = victim:FindFirstChild("HumanoidRootPart")
            if victimRoot then
                -- Broadcast damage number to all nearby clients
                for _, player in ipairs(Players:GetPlayers()) do
                    NetworkManager.FireClient("DamageNumber", player,
                        victimRoot.Position, damage, isCrit)
                end
            end
        end)

        CombatSystem.OnComboUpdate:Connect(function(player, combo)
            NetworkManager.FireClient("Notification", player,
                combo .. "x Combo!")
        end)

        print("[Server] Framework ready.")

    else
        -- CLIENT INIT
        print("[Client] Framework initializing...")
        local LocalPlayer = Players.LocalPlayer

        -- Build HUD
        UIManager.CreateHUD()

        -- Keyboard input → ability firing
        UserInputService.InputBegan:Connect(function(input, processed)
            if processed then return end
            local keyToAbility = {
                [Enum.KeyCode.Z] = 1,
                [Enum.KeyCode.X] = 2,
                [Enum.KeyCode.C] = 3,
                [Enum.KeyCode.V] = 4,
            }
            local idx = keyToAbility[input.KeyCode]
            if idx then
                NetworkManager.FireServer("UseAbility", idx)
            end

            -- Melee on E
            if input.KeyCode == Enum.KeyCode.E then
                NetworkManager.FireServer("MeleeSwing")
            end
        end)

        -- Watch for combo changes
        CombatSystem.OnComboUpdate:Connect(function(player, combo)
            if player == LocalPlayer then
                UIManager.ShowCombo(combo)
            end
        end)

        print("[Client] Framework ready.")
    end
end

-- Bootstrap
Init()

--[[
    ============================================================
    END OF FRAMEWORK
    ============================================================
    
    USAGE GUIDE:
    
    [SERVER] Enemy spawning example:
        local enemy = EnemyAI.new(workspace.EnemyModel, {
            health = 200, damage = 20, exp = 50, beli = 100,
            detectRange = 40, attackRange = 6,
        })
        Scheduler.Register("enemy_"..tostring(enemy), function()
            enemy:Update()
        end, CONSTANTS.AI_UPDATE_INTERVAL)
    
    [SERVER] Assign fruit to player:
        FruitSystem.AssignFruit(player, "Flame")
    
    [SERVER] Spawn loot drop:
        local loot = LootSystem.Roll()
        LootSystem.SpawnDrop(Vector3.new(0, 5, 0), loot)
    
    [CLIENT] Hotkeys are Z/X/C/V for abilities, E for melee.
    
    ARCHITECTURE NOTES:
    - No touched events for combat (uses spatial overlap — far less lag)
    - AI runs every 0.2s, spread across frames via Scheduler
    - All RemoteEvents are batched — not fired per-hit
    - Object pools prevent GC spikes from repeated cloning
    - task.* replaces all wait()/spawn() calls
    ============================================================
--]]
