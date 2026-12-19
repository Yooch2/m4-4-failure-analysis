# 실습 환경 구성과 재현 방법

이 문서는 세 건의 장애 리포트가 **어디서 어떻게 측정된 것인지**를 남긴다.
리포트의 수치는 전부 아래 환경에서 직접 돌려 얻은 것이고, 재현에 필요한 명령도 같이 적었다.

- [1. 왜 선행 미션 컨테이너를 그대로 쓰지 못했나](#1-왜-선행-미션-컨테이너를-그대로-쓰지-못했나)
- [2. 환경 구성](#2-환경-구성)
- [3. 애플리케이션 기동 조건](#3-애플리케이션-기동-조건)
- [4. 환경변수 조합이 시나리오를 고른다](#4-환경변수-조합이-시나리오를-고른다)
- [5. 관제 도구 monitor.sh](#5-관제-도구-monitorsh)
- [6. 재현 명령](#6-재현-명령)
- [7. 이 환경에서 걸렸던 것](#7-이-환경에서-걸렸던-것)

---

## 1. 왜 선행 미션 컨테이너를 그대로 쓰지 못했나

선행 미션 m4-2·m4-3 에서 쓰던 컨테이너(`codyssey-linux`, Ubuntu 22.04 / arm64)를 이어 쓰려고 했는데
두 가지가 걸려서 이번 미션용 컨테이너를 따로 만들었다. 기존 컨테이너는 지우지 않고 정지만 해 두었다.

**(1) 제공 바이너리가 x86-64 전용이다**

```
$ file agent-app-leak
agent-app-leak: ELF 64-bit LSB executable, x86-64, version 1 (SYSV), dynamically linked,
interpreter /lib64/ld-linux-x86-64.so.2, for GNU/Linux 3.2.0, stripped
```

m4-2 때는 `agent-app-linux-x86` 과 `agent-app-linux-arm64` 두 벌이 왔는데 이번 zip 에는 한 벌뿐이다.
작업한 기기가 Apple Silicon 이라 `--platform linux/amd64` 로 띄워야 했다.

**(2) GLIBC 2.38 이상을 요구한다**

Ubuntu 22.04(glibc 2.35)에서 돌리면 파이썬 공유 라이브러리를 못 읽고 바로 죽는다.

```
[PYI-21:ERROR] Failed to load Python shared library '/tmp/_MEIccJptO/libpython3.12.so.1.0':
/lib/x86_64-linux-gnu/libm.so.6: version `GLIBC_2.38' not found
```

그래서 Ubuntu 24.04(glibc 2.39)로 올렸다.

```
$ ldd --version | head -1
ldd (Ubuntu GLIBC 2.39-0ubuntu8.13) 2.39
```

## 2. 환경 구성

```bash
docker run -d --name codyssey-m4-4 --platform linux/amd64 --init --hostname devbox \
  --cap-add NET_ADMIN -v "$PWD:/tmp/provided:ro" \
  ubuntu:24.04 tail -f /dev/null
```

`--init` 을 붙인 이유는 선행 미션에서 겪은 것과 같다. PID 1 이 `tail` 이면 자식 프로세스를 수거하지 않아
좀비(`<defunct>`)가 쌓이고, 이번 미션은 `ps` 출력 자체가 증거라 목록이 지저분해지면 곤란하다.

계정과 디렉토리는 m4-2 에서 정한 것을 그대로 다시 세웠다.

| 자리 | 소유 | 권한 |
|---|---|---|
| `/home/agent-admin/agent-app` | `agent-admin:agent-core` | 0750 |
| `/home/agent-admin/agent-app/upload_files` | `agent-admin:agent-common` | 2770 |
| `/home/agent-admin/agent-app/api_keys` | `agent-admin:agent-core` | 2770 |
| `/home/agent-admin/agent-app/api_keys/secret.key` | `agent-admin:agent-core` | 0640 |
| `/home/agent-admin/agent-app/bin` | `agent-admin:agent-core` | 0751 |
| `/var/log/agent-app` | `agent-admin:agent-core` | 2750 |

로그 디렉토리만 선행 미션과 다르게 **2750**(그룹 쓰기 없음)으로 두었다. m4-2 에서는 여러 계정이
로그를 함께 쓰도록 2770 이었는데, 그러면 같은 그룹 계정이 로그 파일 자리에 미리 심볼릭 링크를
심어 둘 수 있다. 관제 스크립트와 재현 러너가 그 자리에 쓰기를 하므로, 링크가 끼어들면
엉뚱한 파일을 덮어쓰게 된다. 이번 미션에서는 로그를 쓰는 주체가 앱과 관제(둘 다 `agent-admin`)뿐이라
그룹 쓰기를 뺐다. 쓰기 직전에 링크인지 보는 검사도 스크립트에 남겨 두었지만,
**검사와 쓰기 사이의 틈을 없애는 확실한 방법은 디렉토리 권한 쪽이다.**

`bin` 을 0751 로 둔 것도 m4-3 에서 알아낸 것 때문이다. 0750 으로 두면 그 디렉토리를 통과하지 못하는 계정에
`Permission denied` 가 아니라 `command not found` 가 떠서 원인을 엉뚱하게 짚게 된다.

컨테이너 시계가 UTC 라 로그 시각이 9시간 밀려 찍혔다. 리포트의 시각과 실제 작업 시각을 맞추려고
실험 전에 타임존을 먼저 바꿨다.

```bash
ln -sf /usr/share/zoneinfo/Asia/Seoul /etc/localtime && echo Asia/Seoul > /etc/timezone
```

## 3. 애플리케이션 기동 조건

미션 4절 1항의 조건표를 그대로 채웠다. 하나라도 어긋나면 부트 시퀀스 6단계 중 해당 단계가 `[FAIL]` 로
끝나고 그 뒤는 전부 `Skipped due to previous critical failure.` 가 된다.

```
>>> Starting Agent Boot Sequence...
[1/6] Checking User Account               [OK]
   ... Running as service user 'agent-admin' (uid=1003)
[2/6] Verifying Environment Variables     [OK]
   ... All required Envs correct
[3/6] Checking Required Files             [OK]
   ... Verified 'secret.key' with correct key string.
[4/6] Checking Port Availability          [OK]
   ... Port 15034 is available.
[5/6] Verifying Log Permission            [OK]
   ... Log directory is writable: /var/log/agent-app
[6/6] Verifying Mission Environment       [OK]
   ... MEMORY_LIMIT=256MB, CPU_MAX_OCCUPY=50%, MULTI_THREAD_ENABLE=False
------------------------------------------------------------
All Boot Checks Passed!
Agent READY
```

환경변수는 `~/.agent_env` 에 두고 `.bashrc` 와 `.profile` 양쪽에서 읽게 했다.
m4-2 에서 `.bashrc` 에만 넣었다가 `bash -lc` 로 돌릴 때 값이 비는 일을 겪어서다
(비대화형 셸이면 `.bashrc` 가 맨 앞에서 `return` 해 버린다).

```sh
export AGENT_HOME=/home/agent-admin/agent-app
export AGENT_PORT=15034
export AGENT_UPLOAD_DIR=/home/agent-admin/agent-app/upload_files
export AGENT_KEY_PATH=/home/agent-admin/agent-app/api_keys
export AGENT_LOG_DIR=/var/log/agent-app
export MEMORY_LIMIT=256
export CPU_MAX_OCCUPY=50
export MULTI_THREAD_ENABLE=false
```

## 4. 환경변수 조합이 시나리오를 고른다

같은 바이너리인데 환경변수 조합에 따라 전혀 다른 장애가 난다. 기동 직후 「Resource Check」 블록과
`Scenario Selected` 줄을 조합별로 찍어 보고 규칙을 정리했다.

| 조건 | Resource Check 판정 | 선택되는 시나리오 |
|---|---|---|
| `MEMORY_LIMIT` ≤ 256 | `[ WARNING: Recommend Over 256MB ]` | 메모리 누수 → MemoryGuard 강제 종료 |
| `CPU_MAX_OCCUPY` > 50 | `[ WARNING: Recommend Under 50% ]` | CPU 과점유 → 임계 위반 종료 |
| `MULTI_THREAD_ENABLE` = true | `[ WARNING ]` + `POTENTIAL DEADLOCK IN CONCURRENT MODE` | 교착상태 → 무응답 |
| 전부 정상 | 전부 `[ OK ]` | `Healthy System Monitoring` |

세 조건을 동시에 어기면 **교착상태가 먼저 선택된다**(실측). 그래서 메모리·CPU 실험은
`MULTI_THREAD_ENABLE=false` 를 고정해 두고 돌렸다.

이 규칙을 먼저 알아낸 것이 이번 미션에서 제일 중요했다. 모르고 `MEMORY_LIMIT` 만 올리면
"더 오래 버티는" 게 아니라 **시나리오 자체가 바뀌어 버린다.** 조치의 성격이 달라지므로
리포트 4절에서 이 점을 따로 짚었다.

## 5. 관제 도구 monitor.sh

선행 미션 m4-3 에서 만든 `monitor.sh` 를 쓰되 두 군데를 고쳤다.
고친 자리는 스크립트 안에 주석으로 이유를 적어 두었다.

**(1) 프로세스 단위 수치를 같이 잰다**

m4-3 판은 시스템 전체 CPU·메모리만 본다. 그런데 이번 미션 4절 3항은 "시스템 전체 부하가 아닌
특정 프로세스의 CPU 사용률"을 식별하라고 한다. 게다가 이 서버는 메모리가 7.7GB 라
누수가 275MB 까지 쌓여도 전체 사용률로는 3% 남짓이라 눈에 띄지 않는다.

그래서 `/proc/<pid>/stat` 의 utime+stime 델타로 프로세스 CPU 를, `/proc/<pid>/status` 의 VmRSS 로
프로세스 물리 메모리를 같이 재서 로그 한 줄에 `PROC_CPU`, `PROC_RSS` 로 붙였다.

```
[2026-12-20 00:34:50] PROCESS:agent-app-leak PID:3532 CPU:0.6% MEM:10.3% DISK_USED:3% PROC_CPU:0.0% PROC_RSS:79MB
```

`ps` 의 `%cpu` 를 쓰지 않은 이유는 그 값이 **프로세스가 살아온 동안의 평균**이라 급상승 구간을
못 잡기 때문이다. `top` 의 `%CPU` 와 같은 정의(코어 1개 = 100%)로 맞추려고
`/proc/stat` 델타에 코어 수를 곱해 나눴다.

계산식이 맞는지는 실제로 한 코어를 꽉 채우는 부하를 주고 확인했다.

```
$ nohup timeout 15 yes > /dev/null 2>&1 &
부하 프로세스 PID=7508 (yes > /dev/null)
monitor.sh 와 같은 계산식: 100.2%
    PID %CPU     TIME COMMAND
   7508  100 00:00:04 yes
```

`ps` 의 `%CPU 100` 과 같은 값이 나왔다. **이 검증을 해 둔 덕분에 CPU 리포트에서
"관제가 CPU 를 못 재는 것 아니냐"는 의심을 걷어낼 수 있었다.**

**(2) 프로세스가 둘로 뜬다는 점을 반영했다**

이 애플리케이션은 PyInstaller 로 묶인 onefile 바이너리라 실행하면 프로세스가 둘 생긴다.
먼저 뜨는 부트스트랩 부모가 묶인 아카이브를 임시 폴더에 풀고, 실제 파이썬 코드는 자식에서 돈다.

```
agent-a+ 6967 6958 ... agent-app-leak     <- 부트스트랩 부모 (RSS 5MB 고정)
agent-a+ 6969 6967 ... agent-app-leak     <- 실제 작업 프로세스 (여기서 메모리가 쌓인다)
```

`pgrep` 은 PID 순서대로 내보내므로 `head -1` 이면 늘 부모가 잡힌다. 처음에 이걸 모르고 돌렸다가
앱 로그에는 Heap 이 275MB 까지 올라갔는데 관제 로그에는 `PROC_RSS:5MB` 가 줄곧 찍혔다.
앱이 종료시킨 PID(3188)와 관제가 보던 PID(3186)가 달랐던 것이 단서였다.
지금은 걸린 프로세스 중 물리 메모리를 가장 많이 쓰는 쪽을 작업 프로세스로 고른다.

## 6. 재현 명령

`bin/run-case.sh` 가 한 케이스를 돌리고 증거를 모은다.

```
run-case.sh <케이스이름> <MEMORY_LIMIT> <CPU_MAX_OCCUPY> <MULTI_THREAD_ENABLE> <최대관측초>
```

하는 일은 ① 로그를 비우고 ② 그 환경변수로 앱을 띄운 뒤 ③ 살아 있는 동안 `monitor.sh` 를
3초 간격으로 돌리고 ④ 종료를 감지하면(또는 관측 한도에 닿으면) 앱 로그·관제 로그·요약을
`evidence/<케이스이름>/` 에 남기는 것이다. 관측이 끝났는데도 살아 있으면 스레드 상태도 같이 뜬다.

이 저장소에 담긴 여섯 케이스는 이렇게 돌렸다.

```bash
run-case.sh oom-low-100          100 50 false 120
run-case.sh oom-before-256       256 50 false 120
run-case.sh oom-after-512        512 50 false 150
run-case.sh cpu-before-90        512 90 false 120
run-case.sh cpu-after-50         512 50 false 150
run-case.sh deadlock-before-true 512 50 true  120
run-case.sh deadlock-after-false 512 50 false  90
```

## 7. 이 환경에서 걸렸던 것

**앱을 상대 경로로 띄우면 관제가 못 찾는다.**
`/proc/<pid>/cmdline` 에는 실행할 때 쓴 문자열이 그대로 들어간다. `./agent-app-leak` 으로 띄우면
cmdline 도 상대 경로가 되어 `monitor.sh` 의 경로 패턴(`$AGENT_HOME/$APP_BIN`)에 걸리지 않는다.
`ps -ef` 에는 절대 경로가 보여서 더 헷갈렸는데, 그건 Rosetta 래퍼가 덧붙인 것이고 cmdline 에는 없다.
그래서 `run-case.sh` 는 앱을 절대 경로로 띄운다.

**출력을 파일로 바로 보내면 종료 선언 줄이 사라진다.**
파이썬 표준 출력은 터미널이 아니면 블록 버퍼링이 된다. 프로세스가 강제 종료되면 버퍼에 남아 있던
줄이 통째로 날아가서, 처음에는 로그가 이렇게 끊겼다.

```
[CRITICAL] [MemoryGuard] Self-terminating process 7549 to prevent system instability.
(여기서 끝)
```

미션 3절이 필수 증거로 요구하는 `SELF-TERMINATED` / `WATCHDOG` 줄이 바로 이 뒤에 오는 것들이다.
`script -qec` 로 가짜 터미널(pty)을 물려 줄 단위로 흘러나오게 하자 끝까지 남았다.

```
[CRITICAL] [MemoryGuard] Self-terminating process 7549 to prevent system instability.

>>> [SYSTEM] SELF-TERMINATED (Memory Limit Exceeded) <<<

Killed
```

pty 를 물리면 줄 끝에 CR 이 붙으므로 증거를 보존할 때 `tr -d '\r'` 로 떼어 낸다.

**zsh 에서 `set -- $변수` 는 단어로 쪼개지지 않는다.**
케이스 목록을 돌리는 루프를 호스트(zsh)에서 짰다가 인자가 통째로 한 덩어리로 들어갔다.
bash 와 달리 zsh 는 변수 확장에서 단어 분리를 하지 않는다. 실행 자체는 우연히 맞았지만
출력 경로가 깨져서 알았다.
