-- 1인칭 사격 컨트롤: 뷰모델, 반동·탄퍼짐, 조준(ADS/스코프), 스페셜, 앉기, 바닥 색에 따른 이동속도
local Players = game:GetService("Players")
local UserInputService = game:GetService("UserInputService")
local ContextActionService = game:GetService("ContextActionService")
local RunService = game:GetService("RunService")
local TweenService = game:GetService("TweenService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local Config = require(ReplicatedStorage.Shared.Config)
local Weapons = require(ReplicatedStorage.Shared.Weapons)
local WeaponSkins = require(ReplicatedStorage.Shared.WeaponSkins)
local Cosmetics = require(ReplicatedStorage.Shared.Cosmetics)
local ModelKit = require(ReplicatedStorage.Shared.ModelKit)
local SoundBank = require(script.Parent:WaitForChild("SoundBank"))
local CharacterPose = require(script.Parent:WaitForChild("CharacterPose"))

local player = Players.LocalPlayer
local WC = {}

local remotes, HUD, Effects
local enabled = false
local firing = false
local firedThisPress = false
local aiming = false
local crouched = false
local running = false      -- Shift 누르는 동안
local walking = false      -- Z로 켜고 끔
local runBlockedUntil = 0  -- 쏜 직후 잠깐은 달리기 속도 안 붙음
local touchRun = false     -- 모바일 달리기 버튼
local lastFire = 0
local spreadExtra = 0
local localInk = Config.InkMax
local viewmodel = nil
local kick = 0           -- 화면 반동(도)
local vmKick = 0         -- 뷰모델 반동
local melee = false       -- 칼을 든 상태 (X 키)
local sliding, slideT, slideDir, slideSpeed, lastSlide = false, 0, nil, 0, 0 -- 슬라이드 (달리다가 C)
local SLIDE_TIME = 0.75
-- 1인칭 손·동작
local hands = nil          -- { Right = Model, Left = Model, Ball = Part }
local switchT, switchKnife = 0, false -- 총 ↔ 칼 전환(꺼냈다 올리기) 1 → 0
local actionT, actionKind = 0, nil    -- 발사 후 동작: "pump"(산탄총 펌프) / "bolt"(저격총 볼트)
local actionDelay = 0
local throwT = 0                      -- 수류탄 던지기 1 → 0
local slashT, slashHeavy, lastSlash, slashSide = 0, false, 0, 1 -- 칼 휘두르기 연출
local punchPitch, punchYaw = 0, 0 -- 저격총 반동: 조준이 실제로 위로 튀는 양(복귀 안 됨), 몇 프레임에 나눠 적용
local baseHip = nil
local speedTimer = 0
local cellsFolder = nil
local uiMode = false
local thirdPerson = false -- V 키로 1인칭 ↔ 3인칭(어깨 시점) 전환
local modalGui = nil      -- 창이 열려 있는 동안 마우스를 풀어 주는 투명 버튼
local TP_ZOOM = 8         -- 3인칭 카메라 거리
local TP_OFFSET = Vector3.new(2.8, 1.5, 0) -- 어깨 너머: 캐릭터가 화면 왼쪽 아래로 비켜서 조준점을 가리지 않음

-- 3인칭이 실제로 적용 중인지 (3인칭에서도 우클릭 조준 중에는 1인칭 조준경으로 전환)
local function tpActive()
	return thirdPerson and not aiming
end

local function camera()
	return workspace.CurrentCamera
end

local function weapon()
	return Weapons.Get(player:GetAttribute("Weapon"))
end

local function teamColor()
	return player:GetAttribute("TeamColor") or Color3.new(1, 1, 1)
end

local function humanoid()
	local c = player.Character
	return c and c:FindFirstChildOfClass("Humanoid")
end

------------------------------------------------------------------------
-- 뷰모델
------------------------------------------------------------------------
local vmMuzzle = nil      -- 총구 표식 파트 (Blender 모델의 _Muzzle 또는 대체 모델)
local vmLength = 1.5

-- 조준 배율: 총마다 ZoomFov, 3배·6배 스코프 아이템이 있으면 더 크게. 반환: 시야각, 조준점 모양, 배율 글자
local function zoomInfo(w)
	local fov = w.ZoomFov or 56
	local buff = player:GetAttribute("ZoomBuff")
	local untilT = player:GetAttribute("ZoomUntil")
	if buff and untilT and untilT > workspace:GetServerTimeNow() then
		fov = math.min(fov, 70 / buff)
	else
		buff = nil
	end
	local sight = (w.Scope or buff) and "Scope" or (w.Sight or "Dot")
	local mag = 70 / fov
	local txt = (sight == "Scope") and string.format("%.1fx", mag) or nil
	return fov, sight, txt
end
WC.ZoomInfo = zoomInfo
local goldenSpent = false

-- 1인칭 총 모형은 1인칭일 때만, 스코프로 볼 때는 숨김
function WC.UpdateViewmodelParent()
	if not viewmodel then
		return
	end
	local w = weapon()
	local _, sight = zoomInfo(w)
	local show = enabled and not tpActive() and not (aiming and sight == "Scope")
	viewmodel.Parent = show and camera() or nil
	if hands then
		hands.Right.Parent = show and camera() or nil
		hands.Left.Parent = show and camera() or nil
		hands.Ball.Parent = (show and throwT > 0) and camera() or nil
	end
end

------------------------------------------------------------------------
-- 1인칭 손 (장갑 + 소매). 총 종류마다 왼손 위치가 다름
------------------------------------------------------------------------
local SLEEVE = Color3.fromRGB(44, 47, 58) -- 무광 자켓 소매

local function vp(parent, name, size, cf, color, mat)
	local p = Instance.new("Part")
	p.Name = name
	p.Size = size
	p.CFrame = cf
	p.Color = color
	p.Material = mat or Enum.Material.SmoothPlastic
	p.Anchored = true
	p.CanCollide = false
	p.CanQuery = false
	p.CanTouch = false
	p.CastShadow = false
	p.Parent = parent
	return p
end

-- 캐릭터 실제 피부색 (손 → 팔 → 기본 피부색 순)
local function skinColor()
	local c = player.Character
	if c then
		for _, n in ipairs({ "RightHand", "Right Arm", "RightLowerArm", "LeftHand" }) do
			local p = c:FindFirstChild(n)
			if p and p:IsA("BasePart") then
				return p.Color
			end
		end
	end
	return Color3.fromRGB(234, 184, 146)
end

-- 손 하나: 원점 = 손바닥 가운데, 손가락은 앞(-Z) 방향으로 감싸 쥠, 팔은 뒤(+Z)로
-- 실제 캐릭터 손처럼: 피부색 손바닥 + 마디가 굽은 손가락 4개 + 엄지, 팀색은 소매의 얇은 무광 띠에만
local function makeHand(isLeft, accent)
	local m = Instance.new("Model")
	m.Name = isLeft and "LeftHand" or "RightHand"
	local sx = isLeft and -1 or 1
	local skin = skinColor()
	local shade = skin:Lerp(Color3.new(0, 0, 0), 0.12)
	local SM = Enum.Material.SmoothPlastic
	local root = vp(m, "Root", Vector3.new(0.05, 0.05, 0.05), CFrame.new(), skin)
	root.Transparency = 1
	-- 손바닥·손등
	vp(m, "Palm", Vector3.new(0.25, 0.27, 0.3), CFrame.new(0, 0, 0.03), skin, SM)
	vp(m, "Back", Vector3.new(0.24, 0.05, 0.26), CFrame.new(0, 0.14, 0.02), shade, SM)
	-- 손가락 4개: 첫마디는 앞으로, 둘째·셋째 마디는 아래로 굽혀 감싸 쥠
	for i = 1, 4 do
		local x = (-0.09 + (i - 1) * 0.06) * sx
		local len = (i == 2 or i == 3) and 0.13 or 0.11
		local base = CFrame.new(x, 0.07, -0.12)
		local f1 = base * CFrame.Angles(math.rad(-25), 0, 0) * CFrame.new(0, 0, -len / 2)
		vp(m, "Finger" .. i .. "a", Vector3.new(0.055, 0.065, len), f1, skin, SM)
		local tip1 = base * CFrame.Angles(math.rad(-25), 0, 0) * CFrame.new(0, 0, -len)
		local f2 = tip1 * CFrame.Angles(math.rad(-75), 0, 0) * CFrame.new(0, 0, -0.05)
		vp(m, "Finger" .. i .. "b", Vector3.new(0.052, 0.06, 0.1), f2, skin, SM)
		local tip2 = tip1 * CFrame.Angles(math.rad(-75), 0, 0) * CFrame.new(0, 0, -0.1)
		local f3 = tip2 * CFrame.Angles(math.rad(-55), 0, 0) * CFrame.new(0, 0, -0.035)
		vp(m, "Finger" .. i .. "c", Vector3.new(0.05, 0.055, 0.07), f3, shade, SM)
	end
	-- 엄지: 손바닥 옆에서 앞으로 뻗어 손잡이를 눌러 쥠
	local tb = CFrame.new(0.13 * -sx, -0.03, -0.02) * CFrame.Angles(math.rad(-10), math.rad(28 * sx), 0)
	vp(m, "Thumb1", Vector3.new(0.07, 0.07, 0.13), tb * CFrame.new(0, 0, -0.065), skin, SM)
	vp(m, "Thumb2", Vector3.new(0.065, 0.065, 0.1), tb * CFrame.new(0, 0, -0.13) * CFrame.Angles(0, math.rad(-20 * sx), 0) * CFrame.new(0, 0, -0.05), shade, SM)
	-- 손목·팔뚝 소매 (무광 자켓) + 팀색은 얇은 무광 띠 하나
	vp(m, "Wrist", Vector3.new(0.22, 0.24, 0.14), CFrame.new(0, 0, 0.22), skin, SM)
	local arm = CFrame.new(0.08 * sx, -0.08, 0.78) * CFrame.Angles(math.rad(10), math.rad(12 * sx), 0)
	vp(m, "Forearm", Vector3.new(0.3, 0.32, 1.0), arm, SLEEVE, SM)
	vp(m, "Cuff", Vector3.new(0.33, 0.35, 0.1), arm * CFrame.new(0, 0, -0.48), SLEEVE:Lerp(Color3.new(1, 1, 1), 0.1), SM)
	vp(m, "Stripe", Vector3.new(0.335, 0.355, 0.035), arm * CFrame.new(0, 0, -0.4), accent:Lerp(SLEEVE, 0.45), SM)
	m.PrimaryPart = root
	return m
end

-- 총 종류별 손 위치 (총의 손잡이(Anchor)를 기준, 총의 앞이 -Z)
local function handPoses(w, length)
	local right = CFrame.new(0.01, -0.2, 0.1) * CFrame.Angles(math.rad(-12), 0, 0)
	local cls = w.Class or ""
	local left
	if melee then
		return CFrame.new(0.02, -0.05, 0.05) * CFrame.Angles(0, 0, math.rad(10)), nil
	elseif cls == "권총" then
		left = CFrame.new(-0.14, -0.27, 0.06) * CFrame.Angles(math.rad(-10), math.rad(-25), math.rad(20)) -- 두 손으로 감싸 쥠
	elseif cls == "산탄총" then
		left = CFrame.new(-0.04, -0.16, -length * 0.3) * CFrame.Angles(0, 0, math.rad(70)) -- 펌프 손잡이
	elseif cls == "저격총" then
		left = CFrame.new(-0.04, -0.17, -length * 0.26) * CFrame.Angles(0, 0, math.rad(75))
	elseif cls == "유탄발사기" then
		left = CFrame.new(-0.08, -0.22, -length * 0.24) * CFrame.Angles(0, 0, math.rad(60))
	else
		left = CFrame.new(-0.04, -0.15, -length * 0.27) * CFrame.Angles(0, 0, math.rad(75)) -- 소총·기관총: 총열 덮개 아래
	end
	return right, left
end

-- 종류별 발사 반동 세기(화면 위로 튀는 각도) · 발사 후 동작
local KICK = { ["권총"] = 6, ["산탄총"] = 9, ["저격총"] = 8, ["유탄발사기"] = 10, ["따발총"] = 2.4, ["카빈"] = 2.8 }

local function buildHands()
	if hands then
		hands.Right:Destroy()
		if hands.Left then
			hands.Left:Destroy()
		end
		hands.Ball:Destroy()
	end
	local accent = teamColor()
	local ball = vp(nil, "Grenade", Vector3.new(0.42, 0.42, 0.42), CFrame.new(), accent, Enum.Material.Neon)
	ball.Shape = Enum.PartType.Ball
	hands = { Right = makeHand(false, accent), Left = makeHand(true, accent), Ball = ball }
end

local function buildViewmodel()
	if viewmodel then
		viewmodel:Destroy()
	end
	buildHands()
	local w = weapon()
	local m, muzzle
	if melee then
		m = ModelKit.Knife(teamColor(), player:GetAttribute("KnifeModel"), WeaponSkins.LookFor(player, "Knife"))
	else
		local skin = Cosmetics.ById[player:GetAttribute("Skin") or ""]
		local look = WeaponSkins.LookFor(player, w.Id)
		m, muzzle = ModelKit.Gun(w.Id, teamColor(), skin, skin and Cosmetics.MaterialOf(skin.Material) or nil, look)
	end
	m.Name = "Viewmodel"
	-- 1인칭: 스킨의 발광 조명이 손·소매까지 물들이지 않게 조명은 빼고, 입자도 줄임
	for _, d in ipairs(m:GetDescendants()) do
		if d:IsA("Light") then
			d:Destroy()
		elseif d:IsA("ParticleEmitter") then
			d.Rate = d.Rate * 0.4
			d.ZOffset = -1
		end
	end
	m:PivotTo(CFrame.new())
	local _, size = m:GetBoundingBox()
	vmLength = math.max(size.Z, 0.8)
	vmMuzzle = muzzle
	-- 카툰 외곽선 (셀 셰이딩 느낌)
	local hl = Instance.new("Highlight")
	hl.FillTransparency = 1
	hl.OutlineColor = m:GetAttribute("SkinOutline") or Color3.fromRGB(18, 16, 28)
	hl.OutlineTransparency = 0
	hl.DepthMode = Enum.HighlightDepthMode.Occluded
	hl.Parent = m
	if player:GetAttribute("Golden") and not melee then
		ModelKit.SetGolden(m, true)
	end
	viewmodel = m
	WC.UpdateViewmodelParent()
end

local vm = { Aim = 0, Run = 0, Crouch = 0, Phase = 0, SwayX = 0, SwayY = 0, Land = 0, LastLook = nil }
local currentStance = "Normal"
local lastPoseSent, lastPitchSent, lastStanceSent = 0, 999, ""

local function placeViewmodel(dt)
	if not viewmodel then
		return
	end
	local w = weapon()
	local cam = camera()
	local scoped = aiming and w.Scope
	for _, p in ipairs(viewmodel:GetDescendants()) do
		if p:IsA("BasePart") and p:GetAttribute("Kind") ~= "Anchor" and p:GetAttribute("Kind") ~= "Muzzle" then
			p.LocalTransparencyModifier = scoped and 1 or 0
		end
	end
	-- Anchor(손잡이) 기준 위치: 오른쪽 아래(허리 사격) / 화면 가운데(조준)
	local hipOffset = CFrame.new(0.85, -0.95, -1.25)
	local adsOffset = CFrame.new(0, -0.8, -1.0) -- 조준점 아래로 내려 표적이 가리지 않게
	local hum = humanoid()
	local speed = (hum and hum.RootPart) and Vector3.new(hum.RootPart.AssemblyLinearVelocity.X, 0, hum.RootPart.AssemblyLinearVelocity.Z).Magnitude or 0
	local k = 1 - math.exp(-12 * dt)
	vm.Aim = vm.Aim + ((aiming and 1 or 0) - vm.Aim) * k
	vm.Run = vm.Run + ((currentStance == "Run" and 1 or 0) - vm.Run) * k
	vm.Crouch = vm.Crouch + ((crouched and 1 or 0) - vm.Crouch) * k
	-- 걷는 속도에 맞춘 흔들림 (조준 중엔 거의 없음)
	vm.Phase = vm.Phase + dt * (4 + speed * 0.45)
	local amp = math.clamp(speed / 16, 0, 1.6) * (0.045 + vm.Run * 0.05) * (1 - vm.Aim * 0.85)
	local bob = CFrame.new(math.sin(vm.Phase) * amp, -math.abs(math.cos(vm.Phase)) * amp * 0.9, 0) * CFrame.Angles(0, 0, math.sin(vm.Phase) * amp * 0.6)
	-- 화면을 돌리면 총이 살짝 늦게 따라옴 (무게감)
	local look = cam.CFrame.LookVector
	if vm.LastLook then
		local d = cam.CFrame:VectorToObjectSpace(vm.LastLook)
		vm.SwayX = vm.SwayX + (math.clamp(d.X * 3, -0.12, 0.12) - vm.SwayX) * k
		vm.SwayY = vm.SwayY + (math.clamp(d.Y * 3, -0.12, 0.12) - vm.SwayY) * k
	end
	vm.LastLook = look
	local sway = CFrame.new(vm.SwayX * (1 - vm.Aim * 0.7), vm.SwayY * (1 - vm.Aim * 0.7), 0) * CFrame.Angles(vm.SwayY * 0.6, vm.SwayX * 0.8, 0)
	-- 달리기: 총을 비스듬히 내려 듦 / 앉기: 살짝 낮게 / 착지: 툭 내려앉음
	local runPose = CFrame.new(0.25 * vm.Run, -0.3 * vm.Run - 0.06 * vm.Crouch - vm.Land, 0.1 * vm.Run)
		* CFrame.Angles(math.rad(-18) * vm.Run, math.rad(38) * vm.Run, math.rad(12) * vm.Run)
	vm.Land = vm.Land * math.exp(-10 * dt)
	vmKick = vmKick * math.exp(-14 * dt)
	vm.Slide = (vm.Slide or 0) + ((sliding and 1 or 0) - (vm.Slide or 0)) * (1 - math.exp(-14 * dt))
	runPose = runPose * CFrame.new(-0.1 * vm.Slide, -0.15 * vm.Slide, 0) * CFrame.Angles(0, 0, math.rad(-14 * vm.Slide)) -- 슬라이드: 총을 기울임
	local base = hipOffset:Lerp(adsOffset, vm.Aim)
	local cf = cam.CFrame * base * runPose * sway * bob * CFrame.new(0, 0, vmKick * 0.12) * CFrame.Angles(math.rad(vmKick * 3), 0, 0)
	if melee then
		-- 칼: 오른쪽 아래에서 날을 앞으로. 베기 = 오른쪽→왼쪽 대각선 휘두름, 찌르기 = 앞으로 쭉
		slashT = math.max(0, slashT - dt / (slashHeavy and 0.42 or 0.3))
		local p = 1 - slashT
		local s = (slashT > 0) and math.sin(p * math.pi) or 0
		local swing
		if slashHeavy then
			swing = CFrame.new(-0.35 * s, 0.15 * s, -0.9 * s) * CFrame.Angles(math.rad(10 * s), math.rad(25 * s), 0)
		else
			local sweep = (p - 0.5) * 2 * slashSide -- -1 → 1
			swing = (slashT > 0) and (CFrame.new(-0.55 * sweep, 0.25 * s, -0.35 * s) * CFrame.Angles(math.rad(-25 * s), math.rad(-60 * sweep), math.rad(-50 * s)))
				or CFrame.new()
		end
		local knifeBase = CFrame.new(0.95, -0.95, -1.85) * CFrame.Angles(math.rad(12), math.rad(-22), math.rad(-28))
		cf = cam.CFrame * knifeBase * runPose * sway * bob * swing
	end
	-- 총 ↔ 칼 전환: 아래에서 올라오며 꺼냄 (칼은 손안에서 한 바퀴 돌리며)
	local flip = CFrame.new()
	if switchT > 0 then
		switchT = math.max(0, switchT - dt / 0.38)
		local e = switchT * switchT
		cf = cf * CFrame.new(0.1 * e, -0.9 * e, 0.25 * e) * CFrame.Angles(math.rad(-55 * e), math.rad(10 * e), math.rad(25 * e))
		if switchKnife and melee then
			flip = CFrame.Angles(0, 0, math.rad(360 * (1 - (1 - switchT) ^ 0.6)))
		end
	end
	-- 수류탄 던지기: 총을 잠깐 내림
	throwT = math.max(0, throwT - dt / 0.55)
	if throwT > 0 then
		local s = math.sin((1 - throwT) * math.pi)
		cf = cf * CFrame.new(0.15 * s, -0.55 * s, 0.2 * s) * CFrame.Angles(math.rad(-35 * s), math.rad(15 * s), 0)
	end
	-- 발사 후 동작: 펌프(왼손 앞뒤) / 볼트(오른손 젖혔다 당김)
	local rExtra, lExtra = CFrame.new(), CFrame.new()
	if actionKind then
		if actionDelay > 0 then
			actionDelay = actionDelay - dt
		else
			actionT = math.max(0, actionT - dt / (actionKind == "bolt" and 0.6 or 0.4))
			local s = math.sin((1 - actionT) * math.pi)
			if actionKind == "pump" then
				lExtra = CFrame.new(0, 0, 0.38 * s)
				cf = cf * CFrame.Angles(math.rad(4 * s), 0, math.rad(-6 * s))
			elseif actionKind == "bolt" then
				rExtra = CFrame.new(0.12 * s, 0.32 * s, 0.28 * s) * CFrame.Angles(math.rad(25 * s), 0, math.rad(-35 * s))
				cf = cf * CFrame.Angles(0, 0, math.rad(14 * s))
			end
			if actionT <= 0 then
				actionKind = nil
			end
		end
	end
	viewmodel:PivotTo(cf * flip)
	-- 손: 총 손잡이 기준 자세 + 동작
	if hands and hands.Right.Parent then
		local rp, lp = handPoses(w, vmLength)
		hands.Right:PivotTo(cf * rp * rExtra)
		if throwT > 0 then
			-- 왼손: 아래 뒤에서 어깨 위로 들어 올려 앞으로 던짐 (0.55 지점에서 손을 떠남)
			local p = 1 - throwT
			local a = math.clamp(p / 0.55, 0, 1)
			local from = CFrame.new(-0.75, -0.9, -0.4) * CFrame.Angles(math.rad(-30), 0, 0)
			local top = CFrame.new(-0.55, 0.35, 0.1) * CFrame.Angles(math.rad(60), 0, math.rad(20))
			local release = CFrame.new(-0.25, 0.1, -1.6) * CFrame.Angles(math.rad(-20), 0, 0)
			local hcf = (a < 0.6) and from:Lerp(top, a / 0.6) or top:Lerp(release, (a - 0.6) / 0.4)
			if p > 0.55 then
				hcf = release:Lerp(CFrame.new(-0.6, -1.2, -0.8), math.clamp((p - 0.55) / 0.45, 0, 1))
			end
			hands.Left:PivotTo(cam.CFrame * hcf)
			hands.Left.Parent = camera()
			if p < 0.55 then
				hands.Ball.Parent = camera()
				hands.Ball.CFrame = cam.CFrame * hcf * CFrame.new(0, -0.05, -0.32)
			else
				hands.Ball.Parent = nil
			end
		elseif lp then
			hands.Left.Parent = camera()
			hands.Left:PivotTo(cf * lp * lExtra)
			hands.Ball.Parent = nil
		else
			hands.Left.Parent = nil -- 칼: 한 손
			hands.Ball.Parent = nil
		end
		local hide = scoped and 1 or 0
		for _, part in ipairs(hands.Right:GetChildren()) do
			if part:IsA("BasePart") and part.Name ~= "Root" then
				part.LocalTransparencyModifier = hide
			end
		end
	end
end

local function muzzleCFrame()
	if tpActive() then
		local g = player.Character and player.Character:FindFirstChild("SF_Gun")
		if g then
			for _, p in ipairs(g:GetDescendants()) do
				if p:IsA("BasePart") and p:GetAttribute("Kind") == "Muzzle" then
					return p.CFrame
				end
			end
			return g:GetPivot()
		end
	end
	if vmMuzzle and vmMuzzle.Parent then
		return vmMuzzle.CFrame
	end
	return camera().CFrame
end

------------------------------------------------------------------------
-- 사격
------------------------------------------------------------------------
local function coneDir(dir, degrees)
	if degrees <= 0 then
		return dir
	end
	local r = math.rad(degrees)
	local a = math.random() * math.pi * 2
	local m = math.sqrt(math.random()) * r
	return (CFrame.lookAt(Vector3.zero, dir) * CFrame.Angles(math.cos(a) * m, math.sin(a) * m, 0)).LookVector
end

local function currentSpread(w)
	local s = w.Spread + spreadExtra
	if w.HipSpread and not aiming then
		s = w.HipSpread
	end
	if aiming then
		s = s * 0.5
	end
	local hum = humanoid()
	local moving = hum and hum.MoveDirection.Magnitude > 0.1
	if moving and not crouched then
		if running and not aiming then
			s = s + 1.4
		elseif not walking then
			s = s + 0.6
		end
	end
	if walking then
		s = s * 0.7
	end
	if crouched then
		s = s * 0.8
	end
	return s
end

local slash -- 아래에서 정의 (칼 공격)
local function fire()
	if melee then
		slash(false)
		return
	end
	local w = weapon()
	local now = os.clock()
	if now - lastFire < w.FireInterval then
		return
	end
	local golden = player:GetAttribute("Golden") == true and not goldenSpent
	if not golden and localInk < w.InkCost then
		if now - lastFire > 0.35 then
			lastFire = now
			SoundBank.Play("low_ink", nil, 0.6)
			HUD.Banner("잉크 부족! 우리 색 위에서 빠르게 충전돼요", Color3.fromRGB(255, 120, 120))
		end
		return
	end
	local hum = humanoid()
	if not hum or hum.Health <= 0 then
		return
	end
	lastFire = now
	runBlockedUntil = now + 0.4
	if golden then
		goldenSpent = true
	else
		localInk = localInk - w.InkCost
	end

	local cam = camera()
	local origin = cam.CFrame.Position
	local look = cam.CFrame.LookVector
	local spread = golden and 0 or currentSpread(w)
	local range = golden and Config.GoldenRange or w.Range
	local pellets = golden and 1 or w.Pellets
	local params = RaycastParams.new()
	params.FilterType = Enum.RaycastFilterType.Exclude
	params.FilterDescendantsInstances = { player.Character, viewmodel, workspace:FindFirstChild("ClientFX"), workspace:FindFirstChild("FX") }
	if tpActive() then
		-- 3인칭: 조준점이 가리키는 곳을 먼저 찾고, 실제 총알은 머리에서 그쪽으로
		local head = player.Character and player.Character:FindFirstChild("Head")
		if head then
			local aimHit = workspace:Raycast(origin, look * w.Range, params)
			local aimPoint = aimHit and aimHit.Position or (origin + look * w.Range)
			origin = head.Position
			local d = aimPoint - origin
			if d.Magnitude > 0.5 then
				look = d.Unit
			end
		end
	end
	local dirs = {}
	local color = golden and Color3.fromRGB(255, 205, 40) or teamColor()
	local muzzle = muzzleCFrame().Position
	local claims = {}
	for i = 1, pellets do
		local d = coneDir(look, spread)
		dirs[i] = d
		local hit = workspace:Raycast(origin, d * range, params)
		local to = hit and hit.Position or (origin + d * range)
		Effects.Tracer(muzzle, to, color, golden and 0.6 or (w.Id == "Sniper" and 0.3 or 0.16))
		if hit then
			Effects.WallSplat(hit.Instance, hit.Position, hit.Normal, color)
		end
		-- 내 화면에서 캐릭터를 맞혔으면 서버에 알림 (서버가 위치·시야를 검증해 인정)
		if hit then
			local model = hit.Instance:FindFirstAncestorOfClass("Model")
			while model and not model:FindFirstChildOfClass("Humanoid") do
				model = model.Parent and model.Parent:FindFirstAncestorOfClass("Model")
			end
			if model then
				claims[i] = { Part = hit.Instance, Pos = hit.Position }
			end
		end
	end
	remotes.Fire:FireServer(w.Id, origin, dirs, claims)

	Effects.Muzzle(muzzleCFrame(), color)
	SoundBank.Play("fire_" .. string.lower(w.Id), nil, w.StoreModel and 0.75 or 0.55, 0.96 + math.random() * 0.08)
	-- 화면 반동은 작게(복귀 포함), 손맛은 총 모형 반동으로
	kick = math.min(kick + w.Recoil * 0.35, 4)
	vmKick = vmKick + math.min(1.5, w.Recoil * 0.4) * ((KICK[w.Class] or 3) / 3)
	if w.Class == "산탄총" then
		actionKind, actionT, actionDelay = "pump", 1, 0.12
	elseif w.Class == "저격총" then
		actionKind, actionT, actionDelay = "bolt", 1, 0.22
	end
	CharacterPose.Kick(player.Character, w.Recoil)
	if w.KickUp then
		punchPitch = punchPitch + w.KickUp * (aiming and 1 or 0.75)
		punchYaw = punchYaw + (math.random() - 0.5) * w.KickUp * 0.5
	end
	spreadExtra = math.min(w.SpreadMax, spreadExtra + w.SpreadGrow)
	Effects.Shake(w.Recoil * 0.02)
end

------------------------------------------------------------------------
-- 칼 (X 키로 총 ↔ 칼)
------------------------------------------------------------------------
slash = function(heavy)
	local K = Weapons.Knife
	local now = os.clock()
	if now - lastSlash < (heavy and K.HeavyInterval or K.Interval) then
		return
	end
	local hum = humanoid()
	local char = player.Character
	local root = char and char:FindFirstChild("HumanoidRootPart")
	if not hum or hum.Health <= 0 or not root then
		return
	end
	lastSlash = now
	slashT, slashHeavy, slashSide = 1, heavy, -slashSide
	CharacterPose.Slash(player.Character, heavy) -- 3인칭에서도 팔이 휘둘러짐
	-- 베기 궤적 (칼 스킨의 빛 색, 없으면 팀 색)
	local look = WeaponSkins.LookFor(player, "Knife")
	local trailColor = (look and look.Accent) or teamColor()
	if not tpActive() then
		Effects.SlashArc(camera().CFrame * CFrame.new(0, -0.15, 0), heavy, trailColor, slashSide)
	end
	local cam = camera()
	local params = RaycastParams.new()
	params.FilterType = Enum.RaycastFilterType.Exclude
	params.FilterDescendantsInstances = { char, cam }
	-- 1인칭: 눈에서, 3인칭: 캐릭터 가슴에서 바라보는 방향으로 짧게 훑음
	local origin = tpActive() and (root.Position + Vector3.new(0, 1.2, 0)) or cam.CFrame.Position
	local dir = cam.CFrame.LookVector
	local hit = workspace:Spherecast(origin, 1.4, dir * (K.Range + 0.5), params)
	local target = nil
	if hit then
		local m = hit.Instance:FindFirstAncestorOfClass("Model")
		while m and not m:FindFirstChildOfClass("Humanoid") do
			m = m.Parent and m.Parent:FindFirstAncestorOfClass("Model")
		end
		target = m
	end
	remotes.Melee:FireServer("swing", target, heavy)
	SoundBank.Play(target and "knife_hit" or "knife_swing", nil, heavy and 0.8 or 0.65, 0.95 + math.random() * 0.1)
	if target and hit then
		Effects.Splash(hit.Position, teamColor(), heavy and 2 or 1.2)
	end
end

local function setMelee(on)
	if melee == on then
		return
	end
	melee = on
	firing = false
	if aiming then
		aiming = false
		TweenService:Create(camera(), TweenInfo.new(0.12), { FieldOfView = 70 }):Play()
		UserInputService.MouseDeltaSensitivity = 1
	end
	slashT = 0
	switchT, switchKnife = 1, on -- 꺼내는 동작
	if remotes then
		remotes.Melee:FireServer("equip", on)
	end
	if enabled then
		buildViewmodel()
		SoundBank.Play(on and "knife_draw" or "ui_buy", nil, 0.6)
		HUD.Banner(on and "칼 [X] · 좌클릭 베기 · 우클릭 찌르기 · 등 뒤 공격 1.5배 · 이동 속도 ↑" or "총으로 전환 [X]",
			on and Color3.fromRGB(255, 230, 140) or Color3.fromRGB(200, 220, 255))
	end
	if WC.UpdateSpeed then
		WC.UpdateSpeed() -- (아래에서 정의)
	end
end
WC.SetMelee = setMelee

local function special()
	if (player:GetAttribute("Special") or 0) < 1 then
		HUD.Banner("스페셜 게이지가 부족해요 · 더 칠하세요!", Color3.fromRGB(255, 220, 80))
		return
	end
	local cam = camera()
	local params = RaycastParams.new()
	params.FilterType = Enum.RaycastFilterType.Exclude
	params.FilterDescendantsInstances = { player.Character, viewmodel, workspace:FindFirstChild("ClientFX") }
	local hit = workspace:Raycast(cam.CFrame.Position, cam.CFrame.LookVector * 70, params)
	local target = hit and hit.Position or (cam.CFrame.Position + cam.CFrame.LookVector * 70)
	remotes.Special:FireServer(target)
	throwT = 1 -- 왼손으로 던지는 동작
	SoundBank.Play("knife_swing", nil, 0.45, 0.8)
end

local applyViewRef = nil
local onAimChanged = nil -- 휴대폰 [조준 해제] 버튼 표시용
local function setAim(on)
	aiming = on
	if onAimChanged then
		onAimChanged(on)
	end
	local w = weapon()
	local fov = 70
	if on then
		fov = zoomInfo(w)
	end
	TweenService:Create(camera(), TweenInfo.new(0.12), { FieldOfView = fov }):Play()
	-- 확대한 만큼 감도를 낮춰 정밀 조준
	UserInputService.MouseDeltaSensitivity = on and math.clamp(fov / 70, 0.15, 1) or 1
	if thirdPerson and applyViewRef then
		applyViewRef() -- 3인칭 ↔ 1인칭 조준 전환
	end
	WC.UpdateViewmodelParent()
end

local function setCrouch(on)
	local hum = humanoid()
	if not hum then
		return
	end
	if baseHip == nil then
		baseHip = hum.HipHeight
	end
	crouched = on
	hum.HipHeight = on and math.max(0.4, baseHip - 1.1) or baseHip
end

------------------------------------------------------------------------
-- 바닥 색 → 이동 속도
------------------------------------------------------------------------
local function updateSpeed()
	if sliding then
		return -- 슬라이드 중에는 슬라이드가 속도를 직접 정함
	end
	local hum = humanoid()
	local root = player.Character and player.Character:FindFirstChild("HumanoidRootPart")
	if not hum or not root then
		return
	end
	local active = ReplicatedStorage:FindFirstChild("ActiveCells")
	cellsFolder = active and active.Value
	if not cellsFolder then
		return
	end
	local params = RaycastParams.new()
	params.FilterType = Enum.RaycastFilterType.Include
	params.FilterDescendantsInstances = { cellsFolder }
	local hit = workspace:Raycast(root.Position, Vector3.new(0, -6, 0), params)
	local owner = hit and hit.Instance:GetAttribute("Owner") or 0
	local mine = player:GetAttribute("OwnerId")
	local speed = Config.WalkSpeed
	if owner ~= 0 and owner == mine then
		speed = Config.WalkSpeedOwn
	elseif owner ~= 0 then
		speed = Config.WalkSpeedEnemy
	end
	-- Shift를 누르고 있으면 달리기 (입력 이벤트를 놓쳐도 키 상태로 한 번 더 확인)
	running = UserInputService:IsKeyDown(Enum.KeyCode.LeftShift) or UserInputService:IsKeyDown(Enum.KeyCode.RightShift)
		or UserInputService:IsGamepadButtonDown(Enum.UserInputType.Gamepad1, Enum.KeyCode.ButtonL3) or touchRun
	local mode = "일반"
	if crouched then
		speed = speed * Config.CrouchSpeedMul
		mode = "앉기"
	elseif running and not aiming and os.clock() > runBlockedUntil and hum.MoveDirection.Magnitude > 0.1 then
		speed = speed * Config.RunSpeedMul
		mode = "달리기"
	elseif walking then
		speed = speed * Config.WalkSpeedMul
		mode = "걷기"
	end
	if aiming then
		speed = speed * 0.75
	end
	if melee then
		speed = speed * Weapons.Knife.SpeedMul -- 칼을 들면 조금 더 빠름
	end
	hum.WalkSpeed = speed
	if HUD and HUD.SetMove then
		HUD.SetMove(mode)
	end
	currentStance = (mode == "앉기" and "Crouch") or (mode == "달리기" and "Run") or (mode == "걷기" and "Walk") or "Normal"
	CharacterPose.SetLocalStance(currentStance)
end
WC.UpdateSpeed = updateSpeed

------------------------------------------------------------------------
-- 슬라이드: 달리는 중(Shift + 이동) C → 앞으로 미끄러지며 몸을 낮춤 (0.75초), 끝나면 앉은 자세
------------------------------------------------------------------------
local function endSlide()
	if not sliding then
		return
	end
	sliding = false
	lastSlide = os.clock()
	-- Shift를 계속 누르고 있으면 바로 일어나 달리고, 아니면 앉은 자세로 끝남
	local holdRun = UserInputService:IsKeyDown(Enum.KeyCode.LeftShift) or UserInputService:IsKeyDown(Enum.KeyCode.RightShift)
	setCrouch(not holdRun)
	updateSpeed()
end

function WC.TrySlide()
	local hum = humanoid()
	local root = hum and hum.RootPart
	if not hum or not root or hum.Health <= 0 or aiming then
		return false
	end
	local now = os.clock()
	if now - lastSlide < 1.0 or hum.FloorMaterial == Enum.Material.Air then
		return false
	end
	local v = Vector3.new(root.AssemblyLinearVelocity.X, 0, root.AssemblyLinearVelocity.Z)
	if currentStance ~= "Run" or v.Magnitude < Config.WalkSpeed * 0.9 or hum.MoveDirection.Magnitude < 0.1 then
		return false
	end
	sliding = true
	slideT = 0
	slideDir = (hum.MoveDirection.Magnitude > 0.1) and Vector3.new(hum.MoveDirection.X, 0, hum.MoveDirection.Z).Unit or v.Unit
	slideSpeed = math.max(v.Magnitude, hum.WalkSpeed) * 1.45
	if baseHip == nil then
		baseHip = hum.HipHeight
	end
	hum.HipHeight = math.max(0.3, baseHip - 1.3)
	currentStance = "Slide"
	CharacterPose.SetLocalStance("Slide")
	running = false
	SoundBank.Play("slide", nil, 0.6)
	if HUD and HUD.SetMove then
		HUD.SetMove("슬라이드")
	end
	return true
end

-- 기본 이동(입력) 다음 순서에서 슬라이드 방향·속도로 덮어씀
RunService:BindToRenderStep("SF_Slide", Enum.RenderPriority.Input.Value + 1, function(dt)
	if not sliding then
		return
	end
	local hum = humanoid()
	if not hum or hum.Health <= 0 or not enabled then
		sliding = false
		lastSlide = os.clock()
		return
	end
	slideT = slideT + dt
	local f = math.clamp(1 - slideT / SLIDE_TIME, 0, 1)
	hum.WalkSpeed = math.max(Config.WalkSpeed * 0.6, slideSpeed * (0.35 + 0.65 * f))
	hum:Move(slideDir, false)
	if slideT >= SLIDE_TIME or hum.Jump or hum:GetState() == Enum.HumanoidStateType.Jumping then
		endSlide()
	end
end)

------------------------------------------------------------------------
-- 켜기 / 끄기
------------------------------------------------------------------------
local bindAll, unbindAll

local function setModal(on)
	if not modalGui then
		modalGui = Instance.new("ScreenGui")
		modalGui.Name = "SF_Modal"
		modalGui.ResetOnSpawn = false
		modalGui.DisplayOrder = -10
		local b = Instance.new("TextButton")
		b.Name = "Modal"
		b.Size = UDim2.fromOffset(1, 1)
		b.BackgroundTransparency = 1
		b.Text = ""
		b.Modal = true -- 1인칭에서도 마우스 커서를 풀어 줌 (Roblox 공식 방법)
		b.Parent = modalGui
		modalGui.Parent = player:WaitForChild("PlayerGui")
	end
	modalGui.Enabled = on
end

-- 카메라를 강제로 바깥으로 빼서 1인칭 잠금을 확실히 풀기
local function zoomOut(dist)
	player.CameraMinZoomDistance = dist
	player.CameraMaxZoomDistance = math.max(dist, 20)
	task.delay(0.15, function()
		if not enabled or uiMode then
			player.CameraMinZoomDistance = 0.5
			player.CameraMaxZoomDistance = 40
		end
	end)
end

-- 현재 상태(1인칭/3인칭/창 열림)에 맞게 카메라 적용
local function applyView()
	local hum = humanoid()
	if not enabled then
		return
	end
	if uiMode then
		player.CameraMode = Enum.CameraMode.Classic
		UserInputService.MouseIconEnabled = true
		setModal(true)
		return
	end
	setModal(false)
	if tpActive() then
		player.CameraMode = Enum.CameraMode.Classic
		player.CameraMaxZoomDistance = TP_ZOOM
		player.CameraMinZoomDistance = TP_ZOOM
		if hum then
			hum.CameraOffset = TP_OFFSET
			hum.AutoRotate = false
		end
	else
		player.CameraMinZoomDistance = 0.5
		player.CameraMaxZoomDistance = 40
		player.CameraMode = Enum.CameraMode.LockFirstPerson
		if hum then
			hum.CameraOffset = Vector3.zero
			hum.AutoRotate = true
		end
	end
	UserInputService.MouseIconEnabled = false
	WC.UpdateViewmodelParent()
end

applyViewRef = applyView

function WC.ToggleView()
	thirdPerson = not thirdPerson
	applyView()
	if HUD and HUD.Banner then
		HUD.Banner(thirdPerson and "3인칭 시점 [V]" or "1인칭 시점 [V]", Color3.fromRGB(200, 220, 255))
	end
end

local function enable()
	if enabled then
		return
	end
	enabled = true
	localInk = player:GetAttribute("Ink") or Config.InkMax
	buildViewmodel()
	if uiMode then
		WC.SetUIMode(true)
	else
		applyView()
		bindAll()
	end
end

local function disable()
	enabled = false
	firing = false
	sliding = false
	unbindAll()
	setAim(false)
	setCrouch(false)
	player.CameraMode = Enum.CameraMode.Classic
	UserInputService.MouseIconEnabled = true
	UserInputService.MouseBehavior = Enum.MouseBehavior.Default
	setModal(uiMode)
	zoomOut(12) -- 로비에서는 3인칭 + 마우스 자유
	if viewmodel then
		viewmodel:Destroy()
		viewmodel = nil
	end
	local hum = humanoid()
	if hum then
		hum.WalkSpeed = Config.WalkSpeed
		hum.CameraOffset = Vector3.zero
		hum.AutoRotate = true
	end
end

local function onAction(name, inputState)
	if not enabled then
		return Enum.ContextActionResult.Pass
	end
	local began = inputState == Enum.UserInputState.Begin
	if name == "SF_Fire" then
		firing = began
		if began then
			firedThisPress = false
		end
	elseif name == "SF_Aim" then
		if melee then
			if began then
				slash(true) -- 칼: 우클릭 = 강하게 찌르기
			end
		elseif UserInputService.TouchEnabled and not UserInputService.MouseEnabled then
			if began then
				setAim(not aiming) -- 휴대폰: 한 번 누르면 조준, 다시 누르면 해제 (계속 누르고 있지 않아도 됨)
			end
		else
			setAim(began)
		end
	elseif name == "SF_Knife" and began then
		setMelee(not melee)
	elseif name == "SF_Special" and began then
		special()
	elseif name == "SF_Crouch" and began then
		-- 달리는 중에 C → 슬라이드, 아니면 앉기 전환
		if not crouched and not sliding and WC.TrySlide() then
			return Enum.ContextActionResult.Sink
		end
		if sliding then
			return Enum.ContextActionResult.Sink
		end
		setCrouch(not crouched)
		if crouched then
			running = false
		end
	elseif name == "SF_Run" then
		touchRun = (inputState == Enum.UserInputState.Begin) and UserInputService.TouchEnabled
		running = (inputState == Enum.UserInputState.Begin)
		if running and crouched then
			setCrouch(false)
		end
		updateSpeed()
	elseif name == "SF_Walk" and began then
		walking = not walking
		HUD.Banner(walking and "걷기 (조용히 · 정밀 사격) [Z]" or "일반 이동", Color3.fromRGB(200, 220, 255))
		updateSpeed()
	elseif name == "SF_View" and began then
		WC.ToggleView()
	end
	return Enum.ContextActionResult.Sink
end

-- 휴대폰 발사 버튼: 누르고 있으면 계속 쏘고, 누른 채 손가락을 끌면 그대로 시점이 돌아감 (엄지 하나로 쏘면서 조준)
local touchGui = nil
local lookDX, lookDY = 0, 0
local function buildTouchFire()
	if touchGui or not UserInputService.TouchEnabled then
		return
	end
	touchGui = Instance.new("ScreenGui")
	touchGui.Name = "SF_TouchFire"
	touchGui.ResetOnSpawn = false
	touchGui.DisplayOrder = 5
	touchGui.Parent = player:WaitForChild("PlayerGui")
	local function fireButton(pos, size)
		local b = Instance.new("ImageButton")
		b.Size = UDim2.fromOffset(size, size)
		b.AnchorPoint = Vector2.new(0.5, 0.5)
		b.Position = pos
		b.BackgroundColor3 = Color3.fromRGB(255, 60, 140)
		b.BackgroundTransparency = 0.25
		b.AutoButtonColor = false
		b.Image = ""
		b.Parent = touchGui
		local c = Instance.new("UICorner")
		c.CornerRadius = UDim.new(1, 0)
		c.Parent = b
		local st = Instance.new("UIStroke")
		st.Color = Color3.new(1, 1, 1)
		st.Thickness = 3
		st.Transparency = 0.2
		st.Parent = b
		local t = Instance.new("TextLabel")
		t.Size = UDim2.fromScale(1, 1)
		t.BackgroundTransparency = 1
		t.Text = "발사"
		t.TextColor3 = Color3.new(1, 1, 1)
		t.Font = Enum.Font.GothamBlack
		t.TextScaled = true
		t.Parent = b
		local pad = Instance.new("UIPadding")
		pad.PaddingTop = UDim.new(0.3, 0)
		pad.PaddingBottom = UDim.new(0.3, 0)
		pad.PaddingLeft = UDim.new(0.2, 0)
		pad.PaddingRight = UDim.new(0.2, 0)
		pad.Parent = t
		local held, lastPos = nil, nil
		b.InputBegan:Connect(function(input)
			if input.UserInputType ~= Enum.UserInputType.Touch or held then
				return
			end
			held = input
			lastPos = input.Position
			b.BackgroundTransparency = 0.05
			onAction("SF_Fire", Enum.UserInputState.Begin)
		end)
		UserInputService.TouchMoved:Connect(function(input)
			if input == held and lastPos then
				local d = input.Position - lastPos
				lastPos = input.Position
				local cam = workspace.CurrentCamera
				local sens = 0.0055 * ((cam and cam.FieldOfView or 70) / 70)
				lookDX = lookDX + d.X * sens
				lookDY = lookDY + d.Y * sens
			end
		end)
		UserInputService.TouchEnded:Connect(function(input)
			if input == held then
				held = nil
				lastPos = nil
				b.BackgroundTransparency = 0.25
				onAction("SF_Fire", Enum.UserInputState.End)
			end
		end)
		return b
	end
	-- 오른쪽 엄지 자리(점프 버튼 왼쪽 위)에 큰 버튼
	fireButton(UDim2.new(1, -140, 1, -128), 84)
	-- 조준(스코프) 중에는 조준 버튼 자리 위에 눈에 띄는 [조준 해제] 버튼 (스코프 화면에 가려지지 않게 맨 위에)
	local un = Instance.new("TextButton")
	un.Name = "Unscope"
	un.Size = UDim2.fromOffset(92, 64)
	un.AnchorPoint = Vector2.new(0.5, 0.5)
	un.Position = UDim2.new(1, -228, 1, -72)
	un.BackgroundColor3 = Color3.fromRGB(40, 200, 255)
	un.BackgroundTransparency = 0.1
	un.Text = "조준 해제"
	un.TextColor3 = Color3.new(1, 1, 1)
	un.Font = Enum.Font.GothamBlack
	un.TextSize = 18
	un.Visible = false
	un.ZIndex = 10
	un.Parent = touchGui
	local uc = Instance.new("UICorner")
	uc.CornerRadius = UDim.new(0, 16)
	uc.Parent = un
	local us = Instance.new("UIStroke")
	us.Color = Color3.new(1, 1, 1)
	us.Thickness = 3
	us.ApplyStrokeMode = Enum.ApplyStrokeMode.Border
	us.Parent = un
	un.Activated:Connect(function()
		setAim(false)
	end)
	onAimChanged = function(on)
		un.Visible = on
	end
	-- 끌어서 돌린 만큼 카메라 방향에 더함 (기본 카메라는 다음 프레임에 이 방향에서 이어감)
	RunService:BindToRenderStep("SF_TouchLook", Enum.RenderPriority.Camera.Value + 3, function()
		if lookDX == 0 and lookDY == 0 then
			return
		end
		local cam = workspace.CurrentCamera
		local cf = cam.CFrame
		local look = cf.LookVector
		local yaw = math.atan2(-look.X, -look.Z) - lookDX
		local pitch = math.clamp(math.asin(math.clamp(look.Y, -1, 1)) - lookDY, -1.35, 1.35)
		cam.CFrame = CFrame.new(cf.Position) * CFrame.fromOrientation(pitch, yaw, 0)
		lookDX, lookDY = 0, 0
	end)
	touchGui.Enabled = enabled
end
WC.HasTouchFire = function()
	return touchGui ~= nil
end

bindAll = function()
	buildTouchFire()
	if touchGui then
		touchGui.Enabled = true
	end
	-- 휴대폰은 위의 큰 발사 버튼을 쓰므로 기본 터치 버튼은 만들지 않음
	ContextActionService:BindAction("SF_Fire", onAction, not UserInputService.TouchEnabled, Enum.UserInputType.MouseButton1, Enum.KeyCode.ButtonR2)
	ContextActionService:BindAction("SF_Aim", onAction, true, Enum.UserInputType.MouseButton2, Enum.KeyCode.ButtonL2)
	ContextActionService:BindAction("SF_Special", onAction, true, Enum.KeyCode.Q, Enum.KeyCode.ButtonY)
	ContextActionService:BindAction("SF_Crouch", onAction, true, Enum.KeyCode.C, Enum.KeyCode.LeftControl, Enum.KeyCode.ButtonB)
	ContextActionService:BindAction("SF_Run", onAction, true, Enum.KeyCode.LeftShift, Enum.KeyCode.ButtonL3)
	ContextActionService:BindAction("SF_Walk", onAction, false, Enum.KeyCode.Z)
	ContextActionService:SetTitle("SF_Run", "달리기")
	ContextActionService:SetPosition("SF_Run", UDim2.new(1, -165, 1, -235))
	ContextActionService:BindAction("SF_View", onAction, true, Enum.KeyCode.V, Enum.KeyCode.DPadUp)
	ContextActionService:BindAction("SF_Knife", onAction, true, Enum.KeyCode.X, Enum.KeyCode.DPadLeft)
	ContextActionService:SetTitle("SF_Knife", "칼")
	-- 마우스 휠로도 총 ↔ 칼 전환 (한 번 굴릴 때 한 번만)
	local lastWheel = 0
	UserInputService.InputChanged:Connect(function(input, processed)
		if input.UserInputType ~= Enum.UserInputType.MouseWheel or processed then
			return
		end
		if not enabled or uiMode or UserInputService:GetFocusedTextBox() then
			return
		end
		if os.clock() - lastWheel < 0.35 then
			return
		end
		lastWheel = os.clock()
		setMelee(not melee)
	end)
	ContextActionService:SetPosition("SF_Knife", UDim2.new(1, -165, 1, -305))
	ContextActionService:SetTitle("SF_Fire", "발사")
	ContextActionService:SetTitle("SF_Aim", "조준")
	ContextActionService:SetTitle("SF_Special", "스페셜")
	ContextActionService:SetTitle("SF_Crouch", "앉기")
	ContextActionService:SetPosition("SF_Fire", UDim2.new(1, -165, 1, -145))
	ContextActionService:SetPosition("SF_Aim", UDim2.new(1, -250, 1, -95))
	ContextActionService:SetPosition("SF_Special", UDim2.new(1, -250, 1, -170))
	ContextActionService:SetPosition("SF_Crouch", UDim2.new(1, -95, 1, -235))
	ContextActionService:SetTitle("SF_View", "시점")
	ContextActionService:SetPosition("SF_View", UDim2.new(1, -95, 1, -305))
end

unbindAll = function()
	running = false
	if touchGui then
		touchGui.Enabled = false
	end
	firing = false
	for _, n in ipairs({ "SF_Fire", "SF_Aim", "SF_Special", "SF_Crouch", "SF_View", "SF_Run", "SF_Walk", "SF_Knife" }) do
		ContextActionService:UnbindAction(n)
	end
end

-- 피드백/관리자 창이 열려 있는 동안 1인칭 잠금 해제
function WC.SetUIMode(on)
	uiMode = on
	if not enabled then
		-- 로비: 카메라는 이미 3인칭, 커서만 확실히 풀어 줌
		setModal(on)
		if on then
			zoomOut(12)
		end
		return
	end
	if on then
		firing = false
		setAim(false)
		unbindAll()
		applyView()
	else
		applyView()
		bindAll()
	end
end

function WC.Init(remoteFolder, hud, effects)
	remotes = remoteFolder
	HUD = hud
	Effects = effects

	player:GetAttributeChangedSignal("InMatch"):Connect(function()
		if player:GetAttribute("InMatch") then
			enable()
		else
			disable()
		end
	end)
	player:GetAttributeChangedSignal("Ink"):Connect(function()
		localInk = player:GetAttribute("Ink") or localInk
	end)
	player:GetAttributeChangedSignal("Golden"):Connect(function()
		if player:GetAttribute("Golden") then
			goldenSpent = false
			HUD.Banner("황금총 장전! 다음 1발은 맞으면 즉사", Color3.fromRGB(255, 210, 60))
		end
		if enabled then
			buildViewmodel()
		end
	end)
	player:GetAttributeChangedSignal("ZoomBuff"):Connect(function()
		if aiming then
			setAim(true)
		end
	end)
	player:GetAttributeChangedSignal("Skin"):Connect(function()
		if enabled then
			buildViewmodel()
		end
	end)
		player:GetAttributeChangedSignal("WSkinEquip"):Connect(function()
		if enabled then
			buildViewmodel()
		end
	end)
	player:GetAttributeChangedSignal("KnifeModel"):Connect(function()
		if enabled and melee then
			buildViewmodel()
		end
	end)
	-- 서버가 칼 상태를 바꾸면(부활·무기 교체 시 총으로) 맞춤
	player:GetAttributeChangedSignal("Melee"):Connect(function()
		local on = player:GetAttribute("Melee") == true
		if on ~= melee then
			melee = on
			slashT = 0
			if enabled then
				buildViewmodel()
			end
			updateSpeed()
		end
	end)
	-- 무기가 바뀌면(스폰 지점 교체) 1인칭 총 모형·잉크 갱신
	player:GetAttributeChangedSignal("Weapon"):Connect(function()
		melee = false
		switchT, switchKnife = 1, false
		if enabled then
			setAim(false)
			spreadExtra = 0
			localInk = Config.InkMax
			buildViewmodel()
			SoundBank.Play("ui_buy", nil, 0.5)
		end
	end)
	-- 스폰 지점 무기 교체: 숫자 1~6 = 무기 목록 순서, T = 다음 보유 무기
	-- 숫자 = 보유 무기 순서 (교체 바의 [번호]와 같음)
	local NUM = { Enum.KeyCode.One, Enum.KeyCode.Two, Enum.KeyCode.Three, Enum.KeyCode.Four, Enum.KeyCode.Five, Enum.KeyCode.Six,
		Enum.KeyCode.Seven, Enum.KeyCode.Eight, Enum.KeyCode.Nine }
	local function ownedList()
		local s = "," .. (player:GetAttribute("Owned") or "") .. ","
		local out = {}
		for _, w in ipairs(Weapons.List) do
			if string.find(s, "," .. w.Id .. ",", 1, true) and ModelKit.HasStoreModel(w.Id) then
				table.insert(out, w.Id)
			end
		end
		return out
	end
	UserInputService.InputBegan:Connect(function(input, processed)
		if processed or not enabled or uiMode then
			return
		end
		local target = nil
		for i, k in ipairs(NUM) do
			if input.KeyCode == k then
				target = ownedList()[i]
			end
		end
		if input.KeyCode == Enum.KeyCode.T then
			local list = ownedList()
			local cur = player:GetAttribute("Weapon")
			for i, id in ipairs(list) do
				if id == cur then
					target = list[(i % #list) + 1]
				end
			end
			target = target or list[1]
		end
		if not target or target == player:GetAttribute("Weapon") then
			return
		end
		if not player:GetAttribute("SpawnZone") then
			HUD.Banner("무기 교체는 스폰 지점에서만 가능해요 (부활 직후 " .. Config.WeaponSwitchGrace .. "초)", Color3.fromRGB(255, 200, 90))
			return
		end
		remotes.SwitchWeapon:FireServer(target)
	end)
	-- 무기 교체 바를 눌러서 교체 (휴대폰)
	HUD.SwitchHandler = function(target)
		if not enabled or target == player:GetAttribute("Weapon") then
			return
		end
		if not player:GetAttribute("SpawnZone") then
			HUD.Banner("무기 교체는 스폰 지점에서만 가능해요", Color3.fromRGB(255, 200, 90))
			return
		end
		remotes.SwitchWeapon:FireServer(target)
	end
	player.CharacterAdded:Connect(function(char)
		baseHip = nil
		crouched = false
		aiming = false
		melee = false
		slashT = 0
		sliding = false
		if enabled then
			task.defer(function()
				buildViewmodel()
				applyView()
			end)
		end
		-- 외형(피부색)이 늦게 입혀지면 손 색을 다시 맞춤
		task.delay(1.5, function()
			if enabled and player.Character == char then
				buildViewmodel()
				applyView()
			end
		end)
		local hum = char:WaitForChild("Humanoid")
		hum.StateChanged:Connect(function(_, new)
			if new == Enum.HumanoidStateType.Landed then
				vm.Land = 0.18 -- 착지할 때 총이 툭 내려앉음
			end
		end)
		hum.Died:Connect(function()
			firing = false
			setAim(false)
		end)
	end)

	-- 카메라 반동: 기본 카메라 갱신 직후에 덧붙임
	RunService:BindToRenderStep("SF_Mouse", Enum.RenderPriority.Camera.Value + 2, function()
		if uiMode then
			-- 창이 열려 있으면 어떤 시점이든 커서 자유
			UserInputService.MouseBehavior = Enum.MouseBehavior.Default
			UserInputService.MouseIconEnabled = true
			return
		end
		if not enabled then
			return
		end
		UserInputService.MouseBehavior = Enum.MouseBehavior.LockCenter
		local char = player.Character
		local root = char and char:FindFirstChild("HumanoidRootPart")
		if tpActive() and root then
			-- 어깨 시점: 몸이 카메라가 보는 방향을 따라 돎
			local look = camera().CFrame.LookVector
			local flat = Vector3.new(look.X, 0, look.Z)
			if flat.Magnitude > 0.01 then
				root.CFrame = CFrame.lookAt(root.Position, root.Position + flat)
			end
		end
		-- 1인칭: 내 헬멧·가방·손에 든 총이 화면을 가리지 않게 숨김
		if char then
			local hide = tpActive() and 0 or 1
			for _, n in ipairs({ "SF_Helmet", "SF_Backpack", "SF_Gun", "SF_Armor", "SF_Jetpack" }) do
				local g = char:FindFirstChild(n)
				if g then
					for _, p in ipairs(g:GetDescendants()) do
						if p:IsA("BasePart") then
							p.LocalTransparencyModifier = hide
						end
					end
				end
			end
		end
	end)

	-- 카메라 반동: 기본 카메라는 매 프레임 '지난 프레임 카메라 방향'에서 출발하므로
	-- 반동을 통째로 매번 더하면 계속 쌓여 하늘로 솟구침(0.5 버그). 지난 프레임에 더한 만큼 빼고 새 값만 적용
	local lastOffset = CFrame.new()
	RunService:BindToRenderStep("SF_Recoil", Enum.RenderPriority.Camera.Value + 1, function(dt)
		local cam = camera()
		if not enabled or uiMode then
			lastOffset = CFrame.new()
			kick = 0
			return
		end
		kick = kick * math.exp(-14 * dt) -- 빠르게 원위치 (조준점 복귀)
		-- 저격총 반동: 조준 방향 자체를 위로 올림 (돌아오지 않으므로 다시 겨눠야 함)
		local punch = CFrame.new()
		if math.abs(punchPitch) > 0.01 or math.abs(punchYaw) > 0.01 then
			local f = math.min(1, dt * 22)
			punch = CFrame.Angles(math.rad(punchPitch * f), math.rad(punchYaw * f), 0)
			punchPitch = punchPitch * (1 - f)
			punchYaw = punchYaw * (1 - f)
		end
		local offset = CFrame.Angles(math.rad(kick), 0, 0) * Effects.ShakeOffset(dt)
		cam.CFrame = cam.CFrame * lastOffset:Inverse() * punch * offset
		lastOffset = offset
	end)

	RunService.RenderStepped:Connect(function(dt)
		if not enabled then
			return
		end
		local w = weapon()
		if firing then
			if w.Auto or not firedThisPress then
				local before = lastFire
				fire()
				if lastFire ~= before then
					firedThisPress = true
				end
			end
		end
		if os.clock() - lastFire > 0.15 then
			spreadExtra = math.max(0, spreadExtra - dt * 8)
		end
		placeViewmodel(dt)
		-- 달릴 때 시야가 살짝 넓어져 속도감 (조준 중엔 조준 배율 유지)
		if not aiming then
			local cam = camera()
			local target = (currentStance == "Run") and 78 or 70
			cam.FieldOfView = cam.FieldOfView + (target - cam.FieldOfView) * (1 - math.exp(-8 * dt))
		end
		-- 내 조준 각도·자세를 다른 사람에게 공유 (상체가 조준 방향을 따라 움직이게)
		local t = os.clock()
		if t - lastPoseSent > 0.12 and remotes:FindFirstChild("Pose") then
			local pitch = math.deg(math.asin(math.clamp(camera().CFrame.LookVector.Y, -1, 1)))
			if math.abs(pitch - lastPitchSent) >= 2 or currentStance ~= lastStanceSent then
				lastPoseSent, lastPitchSent, lastStanceSent = t, pitch, currentStance
				remotes.Pose:FireServer(pitch, currentStance)
			end
		end
		speedTimer = speedTimer + dt
		if speedTimer > 0.1 then
			speedTimer = 0
			updateSpeed()
		end
		local _, sight, ztxt = zoomInfo(w)
		HUD.Update(currentSpread(w) * 7, w.Id, aiming and sight or nil, aiming and ztxt or nil)
	end)
end

return WC
