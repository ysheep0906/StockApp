<#
.SYNOPSIS
  실습 VM 을 안전한 순서로 정상 종료한다.

.DESCRIPTION
  종료 순서: mon -> backup -> web -> db
  - mon(감시 서버)을 먼저 꺼서, 다른 서버를 끄는 동안 "서버 다운" 경보가 잘못 나가지 않게 한다
  - db 는 web 이 의존하므로 마지막에 끈다
  - VMware Tools 를 통한 정상 종료(soft)만 요청하고, 실제로 꺼질 때까지 기다린다
  - 정해진 시간 안에 꺼지지 않으면 강제 종료할지 사람에게 묻는다 (자동으로 강제 종료하지 않음)
  - 평일 장 운영 시간(09:00~15:40)에는 실행 전에 확인을 받는다
  - 실행 기록은 $log 파일에 남는다

.PARAMETER Yes
  장 운영 시간 확인 질문을 건너뛴다

.PARAMETER ShutdownHost
  모든 VM 이 꺼지면 Windows 도 종료한다. 하나라도 켜져 있으면 Windows 종료는 취소한다

.EXAMPLE
  .\scripts\stop-vms.ps1
  .\scripts\stop-vms.ps1 -ShutdownHost
#>
param(
    [switch]$Yes,
    [switch]$ShutdownHost
)

# ===== 환경에 맞게 수정할 부분 =====
$vmrun      = "C:\Program Files (x86)\VMware\VMware Workstation\vmrun.exe"
$log        = "E:\VM\stop-vms.log"
$timeoutSec = 180
$order = @(
    @{ Name = "mon";    Vmx = "E:\VM\mon\mon.vmx" },
    @{ Name = "backup"; Vmx = "E:\VM\backup\backup.vmx" },
    @{ Name = "web";    Vmx = "E:\VM\web\web.vmx" },
    @{ Name = "db";     Vmx = "E:\VM\db\db.vmx" }
)
# ===================================

function Write-Log([string]$msg, [string]$color = "Gray") {
    $line = "$(Get-Date -Format 'yyyy-MM-dd HH:mm:ss') $msg"
    Add-Content -Path $log -Value $line -Encoding UTF8
    Write-Host $line -ForegroundColor $color
}

function Get-RunningVmx {
    # vmrun list 의 첫 줄은 "Total running VMs: N" 이므로 건너뛴다
    & $vmrun -T ws list | Select-Object -Skip 1 | ForEach-Object { $_.Trim().ToLower() }
}

function Test-Running([string]$vmx) {
    @(Get-RunningVmx) -contains $vmx.ToLower()
}

# ----- 사전 점검 -----
if (-not (Test-Path $vmrun)) {
    Write-Host "vmrun 을 찾을 수 없습니다: $vmrun" -ForegroundColor Red
    exit 1
}
foreach ($vm in $order) {
    if (-not (Test-Path $vm.Vmx)) {
        Write-Host "VM 파일을 찾을 수 없습니다: $($vm.Vmx)" -ForegroundColor Red
        exit 1
    }
}

# 평일 장 운영 시간(누락 재수집 15:40 포함)에는 확인을 받는다
$now       = Get-Date
$isWeekday = $now.DayOfWeek -notin @([DayOfWeek]::Saturday, [DayOfWeek]::Sunday)
$inMarket  = $isWeekday -and ($now.TimeOfDay -ge [TimeSpan]"09:00") -and ($now.TimeOfDay -le [TimeSpan]"15:40")
if ($inMarket -and -not $Yes) {
    $ans = Read-Host "지금은 장 운영 시간(평일 09:00~15:40)입니다. VM 을 끄면 시세 수집과 재수집이 중단됩니다. 계속하려면 yes 를 입력하세요"
    if ($ans -ne "yes") {
        Write-Log "사용자가 취소함 (장 운영 시간)"
        exit 0
    }
}

# ----- 종료 -----
Write-Log "===== VM 종료 시작 =====" "Cyan"
$notStopped = @()

foreach ($vm in $order) {
    $name = $vm.Name
    $vmx  = $vm.Vmx

    if (-not (Test-Running $vmx)) {
        Write-Log "건너뜀: $name (이미 꺼져 있음)"
        continue
    }

    # 정상 종료(soft)는 VM 안의 VMware Tools 가 요청을 받아 OS 에 종료를 지시하는 방식
    $tools = (& $vmrun -T ws checkToolsState $vmx) -join " "
    if ($tools -notmatch "running") {
        Write-Log "경고: $name 의 VMware Tools 가 실행 중이 아님 ($tools). 정상 종료 요청을 보낼 수 없음" "Yellow"
        Write-Log "  -> 직접 종료하세요: ssh $name `"sudo systemctl poweroff`"" "Yellow"
        $notStopped += $name
        continue
    }

    Write-Log "종료 요청: $name"
    & $vmrun -T ws stop $vmx soft | Out-Null

    $deadline = (Get-Date).AddSeconds($timeoutSec)
    while ((Test-Running $vmx) -and ((Get-Date) -lt $deadline)) {
        Start-Sleep -Seconds 3
    }

    if (Test-Running $vmx) {
        Write-Log "경고: $name 이(가) ${timeoutSec}초 안에 꺼지지 않음" "Yellow"
        $ans = Read-Host "$name 을(를) 강제 종료할까요? 전원을 뽑는 것과 같아서 데이터 손상 위험이 있습니다. 강제 종료하려면 yes 를 입력하세요"
        if ($ans -eq "yes") {
            & $vmrun -T ws stop $vmx hard | Out-Null
            Write-Log "강제 종료함: $name (다음 부팅 후 서비스와 데이터 상태를 반드시 확인할 것)" "Red"
        } else {
            Write-Log "강제 종료하지 않음: $name" "Yellow"
            $notStopped += $name
        }
    } else {
        Write-Log "종료 완료: $name" "Green"
    }
}

# ----- 결과 -----
$stillRunning = @($order | Where-Object { Test-Running $_.Vmx } | ForEach-Object { $_.Name })
if ($stillRunning.Count -eq 0) {
    Write-Log "===== 모든 VM 종료 완료 =====" "Green"
} else {
    Write-Log "===== 아직 켜져 있는 VM: $($stillRunning -join ', ') =====" "Yellow"
}

if ($ShutdownHost) {
    if ($stillRunning.Count -gt 0) {
        Write-Log "켜져 있는 VM 이 있어 Windows 종료를 취소함" "Red"
        exit 1
    }
    Write-Log "Windows 종료"
    Stop-Computer
}

if ($stillRunning.Count -gt 0) { exit 1 }
exit 0