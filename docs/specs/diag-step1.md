# 스펙: 기기 목록 연결 진단 (1단계)

- 상태: 구현 및 Windows 실기기 확인 완료 (2026-12-18)
- 대상 버전: v1.2
- 변경 파일: `app/scrcpy-gui.ps1`, 새 파일 `app/kit-diag.ps1`(순수 함수), `tests/Diag.Tests.ps1`
- 새 저장 파일: `%APPDATA%\scrcpy-wireless-kit\last.json`

## 목표

`Get-DeviceList`가 기기 목록과 함께 **단계별 결과와 원인 하나**를 반환하게 한다.
지금은 원인이 무엇이든 "기기를 찾지 못했습니다" 한 줄만 보이는데, 이를 원인별 메시지 7가지로 나눈다.

기존의 자동 복구 동작(mDNS 탐색, adb 재시작, 재탐색)은 바꾸지 않는다. 각 단계에 결과 기록만 붙인다.

## 1. 반환 구조

```powershell
# 변경 전: @($devices)
# 변경 후:
[pscustomobject]@{
    Devices = @(...)          # 기존과 같은 기기 객체
    Steps   = @(              # 진단 단계별 기록
        [pscustomobject]@{ Id = 'adb-start'; Result = 'ok|fail|skip'; Detail = '...' }
    )
    Cause   = 'None|AdbBroken|RestartSkipped|Unpaired|Offline|Unreachable|DebugOff|NotOnNetwork|NoHistory'
}
```

호출하는 곳은 `Update-DeviceCards` 한 곳뿐이다.

## 2. 진단 단계

| # | Id | 하는 일 | 기존 코드 위치 |
|---|---|---|---|
| 1 | `adb-start` | `adb start-server` 종료 코드 확인 | `Get-DeviceList` 첫 줄 |
| 2 | `mdns-scan` | 찾은 `_adb-tls-connect` 서비스 수 기록 | `Get-MdnsAddrs` 호출 |
| 3 | `restart` | `done`, `not-needed`, `skipped-online`, `skipped-scrcpy` 중 하나 | kill-server / start-server 블록 |
| 4 | `connect` | 주소별 `adb connect` 출력 분류 | `foreach ($addr in $services)` (지금은 출력을 버림) |
| 5 | `devices` | 기기 상태를 `device`, `unauthorized`, `offline`으로 분류 | `adb devices` 파싱 |
| 6 | `last-ping` | **기기를 하나도 찾지 못한 경우에만** `last.json`의 IP로 ping (800 ms) | 새로 추가 |

기존 버그: `'^(\S+)\s+device$'` 정규식이 `unauthorized`와 `offline` 기기를 조용히 버린다.
이번 단계에서 이 기기들도 원인 판단에 사용한다. 목록 카드에는 지금처럼 `device` 상태 기기만 표시한다.

## 3. 원인 결정 규칙

위에서부터 처음 맞는 규칙을 적용한다. 특정 기기의 문제(`Unpaired`, `Offline`)를 먼저 본다.
그래서 다른 기기를 찾은 경우에도 페어링이 풀린 기기가 있으면 알린다.
`unauthorized`나 `offline` 상태의 기기는 모델명을 읽을 수 없어, 메시지에는 주소를 넣는다.

| 순서 | 원인 | 조건 | 메시지 (ko) | 메시지 (en) |
|---|---|---|---|---|
| 1 | `AdbBroken` | 1단계 실패 | adb를 시작하지 못했습니다. 다른 adb 프로그램(안드로이드 스튜디오 등)을 닫고 새로고침하세요. | Could not start adb. Close other adb tools (e.g. Android Studio) and click Refresh. |
| 2 | `Unpaired` | 연결 결과가 `auth` 또는 상태가 `unauthorized` | {주소}의 페어링이 풀렸습니다. [기기 추가]로 다시 페어링하세요. | {address} is no longer paired. Pair it again with [Add device]. |
| 3 | `Offline` | 상태가 `offline` | {주소}이(가) 응답하지 않습니다. 기기 화면을 켜고 새로고침하세요. | {address} is not responding. Wake the device and click Refresh. |
| 4 | `None` | 기기를 1대 이상 찾음 | (표시 없음) | (none) |
| 5 | `Unreachable` | 서비스는 있는데 연결 실패 | {주소}에 연결하지 못했습니다. 기기에서 무선 디버깅을 껐다 켜 주세요. | Could not connect to {address}. Turn Wireless debugging off and on again on the device. |
| 6 | `RestartSkipped` | 서비스 0개, `restart = skipped-scrcpy` | 미러링 창이 열려 있어 다시 찾지 않았습니다. 미러링 창을 닫고 새로고침하세요. | A mirroring window is open, so the search was not restarted. Close it and click Refresh. |
| 7 | `NoHistory` | 서비스 0개, 연결 이력 없음 | 기존 "기기를 찾지 못했습니다." 유지 | Existing "No device found." |
| 8 | `DebugOff` | 서비스 0개, 마지막 IP가 ping에 응답 | 기기는 네트워크에 있지만 무선 디버깅이 꺼져 있습니다. 빠른 설정 타일로 켜 주세요. | The device is on the network but Wireless debugging is off. Turn it on (Quick settings tile). |
| 9 | `NotOnNetwork` | 서비스 0개, ping 응답 없음 | 기기가 이 네트워크에 없습니다. PC와 같은 Wi-Fi인지 확인하세요. | The device is not on this network. Check it is on the same Wi-Fi as the PC. |

문자열 키: `DiagAdbBroken`, `DiagRestartSkipped`, `DiagUnpaired`, `DiagOffline`, `DiagUnreachable`, `DiagDebugOff`, `DiagNotOnNetwork` (`$Strings.ko`, `$Strings.en` 둘 다).

## 4. 마지막 연결 기록 `last.json`

결정: 저장한다 (2026-12-16 합의).

```json
{ "R5CT1234ABC": { "ip": "192.168.0.20", "model": "SM-X710", "seenAt": "2026-12-16T10:20:00" } }
```

- 경로: `%APPDATA%\scrcpy-wireless-kit\last.json` (`lang.txt`와 같은 폴더)
- 기기를 찾을 때마다 일련번호를 키로 갱신한다. 포트는 켤 때마다 바뀌므로 저장하지 않는다.
- 파일이 없거나 손상됐거나 쓰기에 실패해도 오류를 내지 않는다. 이 경우 연결 이력이 없는 것으로 처리한다.
- 나중에 U1(기기별 설정 기억)의 `devices.json`으로 합친다.
- 한계: 공유기가 IP를 바꾸면 `DebugOff`를 `NotOnNetwork`로 잘못 판단할 수 있다. 그래서 메시지는 단정하지 않고 확인을 권하는 수준으로 쓴다.

## 5. UI와 로그

- 실패하면 원인 메시지를 `StatusBox`에 표시한다(`Set-Status`).
- 단계 기록은 결과와 관계없이 항상 `%TEMP%\scrcpy-wireless-diag.log`에 덮어쓴다. 나중에 S5(진단 정보 복사)가 이 파일을 쓴다.
- 체크리스트 UI(✓ ✗ –)는 2단계로 미룬다.

## 6. 순수 함수와 테스트

adb, WPF, 파일을 건드리지 않는 함수로 `app/kit-diag.ps1`에 둔다. `scrcpy-gui.ps1`은 이 파일을 dot-source한다.
나중에 `app/kit-core.psm1`로 합칠 수 있다. 테스트: `Invoke-Pester tests` (Pester 5).
`last.json` 병합(`Merge-LastSeen`)과 최근 IP 목록(`Get-RecentIps`)도 같은 파일에 두고 테스트한다.

| 함수 | 입력 → 출력 | 테스트 픽스처 |
|---|---|---|
| `ConvertFrom-AdbDevices` | `adb devices` 출력 줄 → `{Addr, State}` | `device`, `unauthorized`, `offline`, mDNS 이름, 빈 출력, `List of devices attached` 헤더 |
| `Get-ConnectResult` | `adb connect` 출력 → `ok`, `already`, `auth`, `refused`, `other` | `connected to`, `already connected to`, `failed to authenticate`, `Connection refused`, `No route to host` |
| `Resolve-DiagCause` | Steps (+ 기기 상태) → Cause | 원인 8가지 각각, 우선순위 충돌(예: `auth`와 `offline` 동시) |

확인 필요: `adb connect` 실패 문구는 adb 버전마다 다를 수 있다. 동봉된 scrcpy 4.1의 adb로 문구를 확인한 뒤 픽스처를 확정한다. 이건 기기 없이도 존재하지 않는 IP에 연결을 시도하면 확인할 수 있다.

## 7. 완료 기준

- [ ] 정상 경로(기기를 찾은 경우)의 동작과 소요 시간이 바뀌지 않는다. ping은 실패 경로에서만 실행한다.
- [ ] scrcpy 실행 중에는 adb를 재시작하지 않는 기존 규칙을 유지한다.
- [ ] `unauthorized`, `offline` 기기가 원인 메시지에 반영된다.
- [ ] 원인 8가지마다 Pester 테스트가 통과한다.
- [ ] 한국어·영어 메시지가 모두 있고, `.ps1` 파일은 UTF-8 BOM을 유지한다.
- [ ] `last.json`이 없거나 손상돼도 런처가 정상 실행된다.

## 8. 범위 밖

- 방화벽, 서브넷, VPN과 가상 어댑터 검사 (2단계)
- 보내기(`send-to-device.ps1`)에서의 진단 재사용
- 체크리스트 UI
- 새로고침 비동기화 (P1)
