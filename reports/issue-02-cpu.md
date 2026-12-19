# [Bug] CPU 과점유 - 부하가 임계치를 넘자 Watchdog 이 SIGTERM 으로 프로세스를 끊음

> 재현 환경과 측정 방법은 [docs/environment.md](../docs/environment.md) 에 있다.
> 이 리포트의 증거 원문: [`evidence/cpu-before-90`](../evidence/cpu-before-90) · [`evidence/cpu-after-50`](../evidence/cpu-after-50)

## 1. Description (현상 설명)

`CPU_MAX_OCCUPY=90` 으로 띄우면 **37초 만에 프로세스가 끊긴다.**
`[CpuWorker]` 가 보고하는 부하가 5% 에서 시작해 꾸준히 올라가다가 임계치를 넘는 순간
`>>> [SYSTEM] WATCHDOG: INITIATING EMERGENCY ABORT (SIGTERM) <<<` 가 찍히고 셸이 `Terminated` 를 보고한다.

| 항목 | 값 |
|---|---|
| 발생 시각 | 2026-12-20 04:22:25 기동 → 04:23:02 종료 |
| 조건 | `MEMORY_LIMIT=512`, `CPU_MAX_OCCUPY=90`, `MULTI_THREAD_ENABLE=false` |
| 생존 시간 | 37초 |
| 종료 방식 | Watchdog 이 SIGTERM (셸 보고: `Terminated`) |

앞선 [메모리 누수 건](issue-01-oom.md)과 종료 신호가 다르다. 그쪽은 `Killed`(SIGKILL)이고 이쪽은
`Terminated`(SIGTERM)다. **같은 "프로세스가 사라짐" 이라도 누가 어떻게 끊었는지가 신호에 남는다.**

## 2. Evidence & Logs (증거 자료)

### 2-1. 애플리케이션이 보고하는 부하는 확실히 오른다

```
2026-12-20 04:22:53,099 [INFO] [CpuWorker] Current Load: 40.72%
2026-12-20 04:22:56,215 [INFO] [CpuWorker] Current Load: 48.67%
2026-12-20 04:22:59,337 [INFO] [CpuWorker] Current Load: 52.41%
2026-12-20 04:22:59,437 [CRITICAL] [CpuWorker] CPU Threshold Violated! (52.41000000000001%).

>>> [SYSTEM] WATCHDOG: INITIATING EMERGENCY ABORT (SIGTERM) <<<

Terminated
```

**여기서 먼저 짚을 것이 있다. 설정은 `CPU_MAX_OCCUPY=90` 인데 종료는 52.41% 에서 났다.**
90% 에 닿지도 않았는데 "Threshold Violated" 다. 이 점은 3절에서 따로 분석한다.

### 2-2. 그런데 OS 가 보는 CPU 는 거의 움직이지 않는다

부하가 올라가는 구간(기동 26초 후)에 `top` 과 `ps` 를 찍었다.

```
### 수집 시각: 2026-12-20 04:22:51  (CPU 부하 상승 구간)

### top -b -n 2 -d 1  (두 번째 표본이 구간값이다)

top - 04:22:53 up  3:33,  0 user,  load average: 0.01, 0.00, 0.00
Tasks:   1 total,   0 running,   1 sleeping,   0 stopped,   0 zombie
%Cpu(s):  1.3 us,  0.3 sy,  0.4 ni, 97.9 id,  0.0 wa,  0.0 hi,  0.1 si,  0.0 st 
MiB Mem :   7934.1 total,   5919.7 free,    798.9 used,   1467.1 buff/cache     
MiB Swap:   1024.0 total,   1024.0 free,      0.0 used.   7135.2 avail Mem 

    PID USER      PR  NI    VIRT    RES    SHR S  %CPU  %MEM     TIME+ COMMAND
  28301 agent-a+  30  10  317116  30512  12352 S   4.0   0.4   0:00.36 agent-a+

### ps -eo pid,ppid,user,ni,pcpu,rss,etime,comm --sort=-pcpu | head -6
    PID    PPID USER      NI %CPU   RSS     ELAPSED COMMAND
  28625   28580 agent-a+   0  100  7488       00:00 ps
  28626   28580 agent-a+   0 50.0  4684       00:00 head
  28580       0 agent-a+   0  2.7  7020       00:01 bash
  28579   28282 agent-a+   0  2.7  7072       00:01 bash
  28301   28300 agent-a+  10  1.3 30512       00:27 agent-app-leak

### 같은 시각 애플리케이션이 보고한 부하
2026-12-20 04:22:49,987 [INFO] [CpuWorker] Current Load: 37.19%
2026-12-20 04:22:53,099 [INFO] [CpuWorker] Current Load: 40.72%
```

같은 시각(04:22:53)에 세 지표가 이렇게 엇갈린다.

| 출처 | 값 |
|---|---|
| 애플리케이션 `[CpuWorker] Current Load` | **40.72%** |
| `top` 의 `%CPU` (대상 프로세스) | **4.0** |
| `ps` 의 `%cpu` (대상 프로세스) | **1.3** |
| `top` 의 시스템 전체 | `97.9 id` — **거의 놀고 있다** |
| `TIME+` (누적 CPU 시간) | `0:00.36` — 27초 동안 0.36초만 썼다 |

`top` 목록에서 가장 CPU 를 많이 쓴 것이 `ps` 자신(100%)과 `head`(50%)다.
**조회하는 명령이 조회 대상보다 CPU 를 많이 쓰고 있다.**

### 2-3. 관제 로그도 같은 이야기를 한다

```
[2026-12-20 04:22:31] PROCESS:agent-app-leak PID:28301 CPU:0.7% MEM:9.9% DISK_USED:3% PROC_CPU:1.9% PROC_RSS:29MB
[2026-12-20 04:22:35] PROCESS:agent-app-leak PID:28301 CPU:0.7% MEM:10.0% DISK_USED:3% PROC_CPU:1.9% PROC_RSS:29MB
[2026-12-20 04:22:38] PROCESS:agent-app-leak PID:28301 CPU:0.2% MEM:9.8% DISK_USED:3% PROC_CPU:0.0% PROC_RSS:29MB
[2026-12-20 04:22:42] PROCESS:agent-app-leak PID:28301 CPU:0.6% MEM:10.0% DISK_USED:3% PROC_CPU:0.0% PROC_RSS:29MB
[2026-12-20 04:22:46] PROCESS:agent-app-leak PID:28301 CPU:0.4% MEM:10.0% DISK_USED:3% PROC_CPU:0.0% PROC_RSS:29MB
[2026-12-20 04:22:49] PROCESS:agent-app-leak PID:28301 CPU:0.2% MEM:9.8% DISK_USED:3% PROC_CPU:0.0% PROC_RSS:29MB
[2026-12-20 04:22:53] PROCESS:agent-app-leak PID:28301 CPU:1.2% MEM:9.8% DISK_USED:3% PROC_CPU:3.9% PROC_RSS:29MB
[2026-12-20 04:22:57] PROCESS:agent-app-leak PID:28301 CPU:0.8% MEM:10.0% DISK_USED:3% PROC_CPU:4.8% PROC_RSS:29MB
[2026-12-20 04:23:00] PROCESS:agent-app-leak PID:28301 CPU:1.1% MEM:9.6% DISK_USED:3% PROC_CPU:0.0% PROC_RSS:0MB
```

`PROC_CPU` 최대가 **4.8%** 다. 앱이 "52% 넘었다"며 죽는 동안 OS 가 본 점유율은 5% 를 넘지 않았다.
`PROC_RSS` 는 29MB 로 고정이다. 이번엔 메모리가 범인이 아니라는 뜻이고,
[메모리 누수 건](issue-01-oom.md)과 이 건이 서로 다른 장애라는 증거이기도 하다.

> 마지막 줄의 `PROC_RSS:0MB` 는 프로세스가 종료되는 중에 `/proc/<pid>/status` 를 읽어
> 값을 못 가져온 것이다. 관제가 잘못 잰 것이 아니라 그 순간 대상이 사라지는 중이었다.

### 2-4. 관제가 CPU 를 못 재는 것은 아니다 (측정기 검증)

"앱은 52% 라는데 관제는 5% 다" 를 두고 **관제 계산이 틀린 것 아니냐**고 의심할 수 있어서,
실제로 코어 하나를 꽉 채우는 부하를 주고 같은 계산식으로 재 봤다.

```
$ nohup timeout 15 yes > /dev/null 2>&1 &
부하 프로세스 PID=7508 (yes > /dev/null)
monitor.sh 와 같은 계산식: 100.2%
    PID %CPU     TIME COMMAND
   7508  100 00:00:04 yes
```

`ps` 의 `%CPU 100` 과 같은 값이 나왔다. **측정기는 정상이다.**
따라서 2-2, 2-3 의 낮은 수치는 측정 오류가 아니라 **실제로 CPU 를 쓰지 않았다**는 사실이다.

## 3. Root Cause Analysis (원인 분석)

### 3-1. 종료의 직접 원인 — 판정 기준이 설정값이 아니다

설정은 90% 인데 52.41% 에서 끊겼다. 기동 로그를 보면 이유가 드러난다.

```
 [ CPU    ] Limit: 90%  		[ WARNING: Recommend Under 50% ]
```

`CPU_MAX_OCCUPY` 를 50 초과로 주면 기동 단계에서 **"권장치를 벗어난 설정"** 으로 경고가 붙는다.
그리고 실제 런타임 판정은 설정한 90% 가 아니라 **고정 50%** 를 쓴다.
`CPU_MAX_OCCUPY=50` 으로 돌린 비교군에서 `[CpuWorker]` 가 정확히 `Peak reached (50.00%)` 에서
방향을 꺾는 것과 맞물린다.

정리하면 `CPU_MAX_OCCUPY` 는 **"얼마까지 허용할지"가 아니라 "부하를 어디까지 끌어올릴지"** 를 정하는 값이다.
50 을 넘겨 설정하면 워커가 안전선 위로 부하를 밀어 올리게 되고, 그 선을 넘는 순간 Watchdog 이 끊는다.
**설정값을 올려서 여유를 준다고 생각했는데 실제로는 사고가 나도록 만든 것이다.**

### 3-2. 부하의 성격 — 앱 내부 지표와 OS 지표의 괴리

`[CpuWorker] Current Load` 는 **애플리케이션이 스스로 계산해 보고하는 값**이고,
OS 가 실제로 그 프로세스에 배분한 CPU 시간과는 다르다. 27초 동안 누적 CPU 시간이
`0:00.36` 밖에 안 되고(2-2), 관제가 잰 구간 점유율도 5% 를 넘지 않았다(2-3).

같은 구간에 스레드 상태를 봐도 일관된다. 정상 동작 중인 비교군의 워커 스레드는
`hrtimer_nanosleep` 에 머물러 있다. 계산 중이라면 실행(`R`) 상태여야 한다.

```
    PID     TID STAT %CPU     TIME WCHAN                COMMAND
  21825   21825 SNl+  0.0 00:00:00 futex_do_wait        agent-app-leak
  21825   21826 SNl+  0.1 00:00:00 hrtimer_nanosleep    agent-app-leak
  21825   21827 SNl+  0.9 00:00:01 hrtimer_nanosleep    agent-app-leak
```

`hrtimer_nanosleep` 은 `sleep` 으로 깨어날 시각을 기다리는 상태다. 즉 이 워커는
**바쁘게 도는 것이 아니라 주기마다 깨어나 수치를 갱신하고 다시 잠든다.**

따라서 이 장애는 "CPU 자원이 고갈되어 시스템이 느려진 사건"이 아니라
**애플리케이션 내부 보호 정책이 자기 지표를 근거로 스스로를 끊은 사건**이다.
이 구분은 조치가 달라지므로 중요하다. 서버 증설이나 코어 추가로는 아무것도 해결되지 않는다.

### 3-3. CPU 과점유가 실제로 왜 위험한가 (OS 동작 원리)

이번 건에서는 실제 과점유가 아니었지만, 과점유 방지 정책이 왜 필요한지는 짚어 둔다.

리눅스 기본 스케줄러(CFS)는 실행 가능한 프로세스들에 CPU 시간을 나눠 준다.
어느 한 프로세스가 계속 실행 가능 상태로 CPU 를 붙잡으면, 다른 프로세스는 **런큐에서 자기 차례를
기다리는 시간**이 길어진다. 이것이 응답 지연으로 나타난다. CPU 사용률이 100% 라는 것은
"일을 많이 한다"가 아니라 **"대기열이 생기기 시작했다"** 는 뜻이다.

`top` 의 `load average` 가 그 대기열 길이를 보여준다. 이번 수집에서는 `0.01, 0.00, 0.00` 으로
대기가 전혀 없었다. 코어가 10개인 이 서버에서 load average 가 10 을 넘기 시작하면
그때부터 실제 지연이 체감된다.

또 하나, 이 프로세스는 기동할 때 스스로 우선순위를 낮춘다.

```
2026-12-20 04:22:26,115 [INFO] [SafetyGuard] Process priority lowered (nice=10).
```

`top` 출력의 `NI 10`, `PR 30` 이 그 결과다. nice 값이 높을수록 스케줄러가 뒤로 미루므로,
설령 이 프로세스가 바빠지더라도 **다른 프로세스가 먼저 CPU 를 받는다.** 과점유가 시스템 전체로
번지지 않게 하는 또 하나의 장치다.

## 4. Workaround & Verification (조치 및 검증)

### 4-1. 조치

환경변수 `CPU_MAX_OCCUPY` 를 90 에서 **50** 으로 내렸다. 권장 범위 안으로 되돌린 것이다.
검증은 재현 러너로 돌렸고, 러너가 그 값을 환경변수로 주입해 기동한다.

```bash
run-case.sh cpu-after-50 512 50 false 150
#            케이스이름       ^CPU_MAX_OCCUPY
```

상시 적용한다면 `~/.agent_env` 의 `export CPU_MAX_OCCUPY` 값을 50 이하로 두면 된다.

### 4-2. Before & After

| | Before (`CPU_MAX_OCCUPY=90`) | After (`CPU_MAX_OCCUPY=50`) |
|---|---|---|
| 생존 시간 | 37초 | **150초 관측 중 종료 없음** |
| 기동 판정 | `[ WARNING: Recommend Under 50% ]` | `[ OK ]` |
| 보고된 부하 최대 | 52.41% → 임계 위반 | 50.00% 에서 반환 |
| `Threshold Violated` | **1회** | **0회** |
| `Peak reached` / `Cooldown complete` | 0회 / 0회 | **3회 / 3회** |
| 종료 로그 | `WATCHDOG: INITIATING EMERGENCY ABORT (SIGTERM)` | 없음 |
| 실제 `PROC_CPU` 최대 | 4.8% | 4.9% |

After 에서는 부하가 50% 에 닿으면 스스로 방향을 꺾고 5% 까지 내려갔다가 다시 오른다.
관측하는 동안 이 주기가 3회 돌았고 한 번도 끊기지 않았다.

```
2026-12-20 01:07:04,061 [INFO] [CpuWorker] Peak reached (50.00%). Starting cooldown...
2026-12-20 01:07:25,835 [INFO] [CpuWorker] Cooldown complete (5.00%). Resuming load increase...
2026-12-20 01:08:03,180 [INFO] [CpuWorker] Peak reached (50.00%). Starting cooldown...
2026-12-20 01:08:40,506 [INFO] [CpuWorker] Cooldown complete (5.00%). Resuming load increase...
2026-12-20 01:09:05,400 [INFO] [CpuWorker] Peak reached (50.00%). Starting cooldown...
2026-12-20 01:09:42,741 [INFO] [CpuWorker] Cooldown complete (5.00%). Resuming load increase...
```

**실제 `PROC_CPU` 가 Before 와 After 가 거의 같다**(4.8% vs 4.9%)는 점이 중요하다.
OS 관점에서는 두 경우에 벌어진 일이 사실상 같았다. 달라진 것은 애플리케이션이
자기 지표를 어디까지 밀어 올렸는가뿐이다.

### 4-3. 이 조치의 성격

메모리 건과 달리 이쪽은 **설정을 원래 있어야 할 값으로 되돌린 것**이라 성격이 낫다.
`CPU_MAX_OCCUPY` 가 "부하 상한"이 아니라 "부하 목표치"로 동작하므로, 권장 범위(50 이하)를
지키는 것이 정상 운영이고 90 은 애초에 잘못된 설정이었다.

다만 이것으로 끝난 것은 아니다. After 에서도 부하는 50% 까지 올라갔다 내려오기를 반복한다.
워커가 부하를 계속 끌어올리는 동작 자체는 그대로이고, 상한선에 닿기 직전까지 가는 것도 그대로다.
설정 하나가 잘못되면 바로 임계를 넘는 구조라는 뜻이다.

### 4-4. 근본 해결 제안

1. **설정 검증을 기동 시 차단으로 바꾼다.** 지금은 `CPU_MAX_OCCUPY=90` 을 주면 경고만 하고
   그대로 기동한 뒤 37초 만에 죽는다. 권장 범위를 벗어난 값이면 **부트 시퀀스에서 실패시키는 편이**
   운영에 안전하다. 죽을 걸 알면서 띄우는 것보다 안 뜨는 쪽이 원인 파악도 빠르다.
2. **변수 이름과 동작을 일치시킨다.** `CPU_MAX_OCCUPY`(최대 점유)라는 이름을 보면 "허용 상한"으로
   읽히는데 실제로는 "목표 부하"다. 값을 올리면 안전해질 것이라고 오해하게 만든다.
   `CPU_TARGET_LOAD` 같은 이름이었으면 이번 설정 실수 자체가 안 났을 것이다.
3. **판정 기준을 로그에 드러낸다.** 설정 90 인데 52% 에서 끊긴 이유를 알아내는 데 비교 실행이 필요했다.
   `Threshold Violated` 줄에 **어떤 기준값과 비교했는지**를 같이 찍으면 리포트 작성자가 추측할 일이 없다.
4. **관제에 앱 지표를 함께 수집한다.** 이번 장애는 OS 지표(`PROC_CPU` 5%)만 보면 아무 일도 없는 것처럼
   보인다. 애플리케이션이 자기 보호 정책의 근거로 삼는 지표는 OS 밖에 있으므로,
   `[CpuWorker] Current Load` 같은 값을 관제가 같이 긁어 와야 종료를 예측할 수 있다.
