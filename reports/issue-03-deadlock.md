# [Bug] 교착상태 - 두 워커 스레드가 서로의 락을 기다려 프로세스가 무응답으로 멈춤

> 재현 환경과 측정 방법은 [docs/environment.md](../docs/environment.md) 에 있다.
> 이 리포트의 증거 원문: [`evidence/deadlock-before-true`](../evidence/deadlock-before-true) · [`evidence/deadlock-after-false`](../evidence/deadlock-after-false)

## 1. Description (현상 설명)

`MULTI_THREAD_ENABLE=true` 로 띄우면 **프로세스가 죽지 않고 멈춘다.**
앞의 두 건과 달리 종료 메시지도 없고 PID 도 그대로 남아 있다. 그런데 로그가 더 이상 찍히지 않고
CPU 와 메모리도 전혀 움직이지 않는다.

| 항목 | 값 |
|---|---|
| 발생 시각 | 2026-12-20 01:09:46 기동 → 01:09:55 이후 무응답 |
| 조건 | `MEMORY_LIMIT=512`, `CPU_MAX_OCCUPY=50`, `MULTI_THREAD_ENABLE=true` |
| 마지막 로그 | 01:09:55,294 (기동 9초 후) |
| 관측 종료 | 01:12:52 — **2분 57초 동안 로그 0줄** |
| 프로세스 상태 | 살아 있음 (PID 24126 유지) |

**이 상태가 운영에서 가장 다루기 까다롭다.** 프로세스가 죽으면 감시 도구가 재시작이라도 하지만,
살아는 있는데 일을 안 하면 "정상"으로 집계된다. 실제로 선행 미션에서 만든 `monitor.sh` 의
프로세스·포트 점검은 이 상태에서도 **전부 `[OK]` 를 낸다.** PID 가 있고 포트도 열려 있기 때문이다.

## 2. Evidence & Logs (증거 자료)

### 2-1. PID 가 존재한다

```
### ps -ef | grep agent  (PID 존재 증거)
agent-a+   24122   24107  0 01:09 ?        00:00:00 script -qec /home/agent-admin/agent-app/agent-app-leak /dev/null
agent-a+   24124   24122  0 01:09 pts/0    00:00:00 sh -c /home/agent-admin/agent-app/agent-app-leak
agent-a+   24125   24124  0 01:09 pts/0    00:00:00 /home/agent-admin/agent-app/agent-app-leak
agent-a+   24126   24125  0 01:09 pts/0    00:00:00 /home/agent-admin/agent-app/agent-app-leak
```

실제 파이썬 코드가 도는 것은 맨 아래 **24126** 이다. 위의 `script` 와 `sh -c` 는 로그를 줄 단위로
받으려고 물린 가짜 터미널이고, 24125 는 PyInstaller 부트스트랩이다
(자세한 사정은 [docs/environment.md 7절](../docs/environment.md#7-이-환경에서-걸렸던-것)).

### 2-2. 스레드가 전부 잠들어 있다

```
### ps -L -p 24126  (스레드별 상태. S=대기, R=실행)
    PID     TID STAT %CPU     TIME WCHAN                COMMAND
  24126   24126 SNl+  0.0 00:00:00 futex_do_wait        agent-app-leak
  24126   24185 SNl+  0.0 00:00:00 futex_do_wait        agent-app-leak
  24126   24186 SNl+  0.0 00:00:00 futex_do_wait        agent-app-leak
```

읽는 법:

- 스레드가 **3개**다. 메인 스레드(24126)와 워커 둘(24185, 24186).
- `STAT` 의 첫 글자가 전부 **`S`**(interruptible sleep)다. 실행 중(`R`)인 스레드가 하나도 없다.
- `WCHAN` 이 전부 **`futex_do_wait`** 다. **이것이 결정적 증거다.** futex 는 fast userspace mutex 의
  줄임말로, 파이썬의 `threading.Lock` 이 경합 상태가 되면 커널의 futex 로 내려와 잠든다.
  세 스레드가 모두 여기 있다는 것은 **전부 남의 락을 기다리는 중**이라는 뜻이다.
- `TIME` 이 전부 `00:00:00` 이다. 기동 후 3분이 지나도록 CPU 시간을 한 틱도 쓰지 않았다.

```
### top -H -b -n 1 -p 24126  (스레드별 CPU)
Threads:   3 total,   0 running,   3 sleeping,   0 stopped,   0 zombie
    PID USER      PR  NI    VIRT    RES    SHR S  %CPU  %MEM     TIME+ COMMAND
  24126 agent-a+  30  10  464496  30296  12352 S   0.0   0.4   0:00.13 agent-a+
  24185 agent-a+  30  10  464496  30296  12352 S   0.0   0.4   0:00.00 agent-a+
  24186 agent-a+  30  10  464496  30296  12352 S   0.0   0.4   0:00.00 agent-a+
```

`0 running, 3 sleeping` 이고 세 스레드 모두 `%CPU 0.0` 이다.
워커 둘(24185, 24186)은 누적 CPU 시간이 **`0:00.00`** 으로 아예 일을 시작조차 못 했다.

```
### /proc/24126/status 발췌
State:	S (sleeping)
Threads:	3
VmRSS:	   30296 kB
```

### 2-3. 관제 데이터가 완전히 정체한다

3초 간격으로 50번 측정한 결과인데, 처음과 마지막이 같다.

```
[2026-12-20 01:09:51] PROCESS:agent-app-leak PID:24126 CPU:0.4% MEM:10.7% DISK_USED:3% PROC_CPU:0.0% PROC_RSS:29MB
[2026-12-20 01:12:50] PROCESS:agent-app-leak PID:24126 CPU:0.7% MEM:10.8% DISK_USED:3% PROC_CPU:0.0% PROC_RSS:29MB
```

50개 표본 전체를 집계하면 이렇다.

| 지표 | 값의 종류 |
|---|---|
| `PROC_RSS` | **`29MB` 한 가지뿐** (50개 표본 전부 동일) |
| `PROC_CPU` | **`0.0%` 한 가지뿐** |

비교군(`MULTI_THREAD_ENABLE=false`)에서 같은 방식으로 잰 값은 이렇게 다르다.

| 지표 | 교착상태 (true) | 정상 (false) |
|---|---|---|
| `PROC_RSS` 값의 종류 | 1가지 (29MB 고정) | **19가지** (29MB → 529MB 변동) |
| `PROC_CPU` 최대 | **0.0%** | 4.9% |
| 앱 로그 줄 수 | **42줄** (9초 만에 멈춤) | 134줄 (관측 끝까지 기록) |
| 마지막 로그 시각 | 01:09:55 (관측 종료는 01:12:52) | 01:14:48 (관측 종료 시각과 같음) |

**"변화가 없다"를 수치로 보이는 방법이 중요하다.** 값이 낮은 것이 아니라 **값이 하나뿐**이라는 것이
정체의 증거다. 평균이나 최대값만 보면 CPU 가 한가한 정상 상태와 구분되지 않는다.

### 2-4. 마지막 로그가 원인을 그대로 말해 준다

```
2026-12-20 01:09:48,281 [WARNING] [AgentWorker] Initializing concurrent transaction processors...
2026-12-20 01:09:48,281 [WARNING] [System] CAUTION: Strict resource locking is enabled.
2026-12-20 01:09:53,292 [INFO] [Worker-Thread-1] Process Started. Attempting to lock [Shared_Memory_A]...
2026-12-20 01:09:53,293 [INFO] [AgentWorker][Worker-Thread-2] Process Started. Attempting to lock [Socket_Pool_B]...
2026-12-20 01:09:53,293 [INFO] [AgentWorker][Worker-Thread-1] LOCK ACQUIRED: [Shared_Memory_A]. (Holding...)
2026-12-20 01:09:53,293 [INFO] [AgentWorker] Waiting for worker threads to complete transactions...
2026-12-20 01:09:53,293 [INFO] [AgentWorker][Worker-Thread-2] LOCK ACQUIRED: [Socket_Pool_B]. (Holding...)
2026-12-20 01:09:53,293 [INFO] [AgentWorker][Worker-Thread-1] Processing critical data in Memory A...
2026-12-20 01:09:53,294 [INFO] [AgentWorker][Worker-Thread-2] Establishing network connections in Pool B...
2026-12-20 01:09:55,294 [INFO] [AgentWorker][Worker-Thread-1] Need resource [Socket_Pool_B] to finish job.
2026-12-20 01:09:55,294 [INFO] [AgentWorker][Worker-Thread-1] WAITING for [Socket_Pool_B]... (Status: BLOCKED)
2026-12-20 01:09:55,294 [INFO] [AgentWorker][Worker-Thread-2] Need resource [Shared_Memory_A] to write logs.
2026-12-20 01:09:55,294 [INFO] [AgentWorker][Worker-Thread-2] WAITING for [Shared_Memory_A]... (Status: BLOCKED)
```

이 13줄이 사건 전부다. 01:09:55,294 이후로는 아무것도 없다.

## 3. Root Cause Analysis (원인 분석)

### 3-1. 로그로 그린 자원 점유 관계

| 스레드 | 쥐고 있는 것 | 기다리는 것 |
|---|---|---|
| Worker-Thread-1 | `Shared_Memory_A` | `Socket_Pool_B` |
| Worker-Thread-2 | `Socket_Pool_B` | `Shared_Memory_A` |

그림으로 보면 고리가 닫힌다.

```
   Worker-Thread-1 ──(Shared_Memory_A 보유)──┐
         ▲                                   │
         │ Shared_Memory_A 를 기다림           │ Socket_Pool_B 를 기다림
         │                                   ▼
   Worker-Thread-2 ──(Socket_Pool_B 보유)────┘
```

Thread-1 은 Thread-2 가 `Socket_Pool_B` 를 놓아야 진행하고, Thread-2 는 Thread-1 이
`Shared_Memory_A` 를 놓아야 진행한다. **둘 다 상대가 먼저 놓기를 기다리므로 영원히 풀리지 않는다.**
메인 스레드는 `Waiting for worker threads to complete transactions...` 에서 두 워커의 완료를
기다리고 있으므로 같이 묶인다. 2-2 에서 스레드 **셋 모두** `futex_do_wait` 였던 것이 이 때문이다.

### 3-2. 교착상태 4대 조건 대조

교착상태는 아래 네 조건이 **동시에** 성립할 때만 생긴다. 이번 건은 네 개가 모두 맞는다.

| 조건 | 이번 건에서 | 근거 |
|---|---|---|
| **상호 배제**<br>(Mutual Exclusion) | 두 자원 모두 한 번에 하나의 스레드만 쥘 수 있다 | `LOCK ACQUIRED` 뒤 다른 쪽이 `WAITING` 으로 간다. 기동 로그의 `CAUTION: Strict resource locking is enabled.` 가 이 정책을 알린다 |
| **점유 대기**<br>(Hold and Wait) | 하나를 쥔 채로 다른 하나를 기다린다 | Thread-1 이 `[Shared_Memory_A]. (Holding...)` 상태에서 `Need resource [Socket_Pool_B]` 로 간다. 쥔 것을 놓지 않는다 |
| **비선점**<br>(No Preemption) | 남이 쥔 락을 빼앗을 수 없다 | 3분이 지나도 둘 다 그대로다. 타임아웃으로 포기하는 로그도 없다 |
| **순환 대기**<br>(Circular Wait) | 대기 관계가 고리를 이룬다 | 3-1 의 표와 그림. 1→2→1 로 닫힌다 |

이 중 **하나만 깨도 교착은 성립하지 않는다.** 4절의 조치와 제안은 이 네 조건 중 어느 것을
건드리는지로 정리했다.

### 3-3. 왜 "식사하는 철학자들" 과 같은 구조인가

철학자 다섯이 둥근 식탁에 앉아 있고 포크는 각자 사이에 하나씩, 총 다섯 개가 있다.
식사하려면 양쪽 포크가 둘 다 필요하다. 모두가 동시에 **왼쪽 포크를 먼저 집으면**
각자 포크 하나씩을 쥔 채 오른쪽 포크를 기다리게 되고, 아무도 먹지 못한다.

이번 건은 철학자가 둘인 축소판이다. Thread-1 은 A 를 먼저, Thread-2 는 B 를 먼저 집었다.
**문제의 뿌리는 두 스레드가 자원을 집는 순서가 서로 반대**라는 데 있다.
둘 다 "A 먼저, 그다음 B" 순서로 집었다면, 늦게 온 쪽은 A 앞에서 기다릴 뿐
B 를 쥔 채로 멈추지 않으므로 고리가 생기지 않는다.

### 3-4. 운영 관점에서 이 상태가 위험한 이유

- **감시를 통과한다.** PID 가 있고 포트가 열려 있어 프로세스 점검과 포트 점검이 모두 `[OK]` 다.
  장애 알림이 울리지 않는다.
- **자원을 점유한 채로 멈춘다.** 락뿐 아니라 메모리 30MB 와 열어 둔 소켓을 계속 쥐고 있다.
  같은 자원을 쓰려는 다른 요청도 함께 멈춘다.
- **스스로 회복하지 못한다.** 메모리·CPU 건은 애플리케이션이 스스로 끊기라도 했는데,
  이 상태에는 그런 장치가 없다. 사람이 `kill` 하기 전까지 그대로다.

## 4. Workaround & Verification (조치 및 검증)

### 4-1. 조치

환경변수 `MULTI_THREAD_ENABLE` 을 `true` 에서 **`false`** 로 바꿔 다시 띄웠다.
동시 실행을 끄는 것이므로 **「상호 배제」조건 자체를 없애는** 방향의 조치다.

```bash
run-case.sh deadlock-after-false 512 50 false 90
#            케이스이름                  ^MULTI_THREAD_ENABLE
```

### 4-2. Before & After

| | Before (`true`) | After (`false`) |
|---|---|---|
| 기동 판정 | `[ THREAD ] Concurrency: True 		[ WARNING ]` | `[ THREAD ] Concurrency: False 		[ OK ]` |
| 기동 경고 | `POTENTIAL DEADLOCK IN CONCURRENT MODE` | 없음 |
| 로그 기록 | 9초 만에 멈춤 (42줄) | **관측 끝까지 계속** (134줄) |
| `PROC_RSS` | 29MB 고정 (50표본 전부) | 29 → 529MB 변동 (19가지 값) |
| `PROC_CPU` 최대 | 0.0% | 4.9% |
| 스레드 `WCHAN` | 셋 다 `futex_do_wait` | `futex_do_wait` 1 + **`hrtimer_nanosleep` 2** |
| `WAITING ... BLOCKED` | 2회 | **0회** |

After 의 스레드 상태다.

```
    PID     TID STAT %CPU     TIME WCHAN                COMMAND
  26774   26774 SNl+  0.1 00:00:00 futex_do_wait        agent-app-leak
  26774   26775 SNl+  0.2 00:00:00 hrtimer_nanosleep    agent-app-leak
  26774   26776 SNl+  0.9 00:00:01 hrtimer_nanosleep    agent-app-leak
```

**`WCHAN` 의 차이를 읽는 것이 핵심이다.** 교착 때는 셋 다 `futex_do_wait`(락 대기)였는데,
정상일 때는 워커 둘이 `hrtimer_nanosleep`(다음 주기까지 대기)에 있다.
잠들어 있다는 점은 같지만 **무엇을 기다리느냐가 다르다.** 전자는 다른 스레드가 깨워 주지 않으면
영원히 못 깨고, 후자는 정해진 시각이 되면 커널이 깨운다. 누적 CPU 시간도 `0:00.01` 로
0 이 아니다. 실제로 일하고 있다는 뜻이다.

남은 `futex_do_wait` 하나는 메인 스레드다. 워커들이 끝나기를 기다리는 정상적인 `join` 대기이므로
교착과 무관하다. **`futex_do_wait` 가 보인다고 전부 교착은 아니다**는 점도 이 비교로 확인된다.

### 4-3. 이 조치의 성격 — 기능을 끈 것이다

`MULTI_THREAD_ENABLE=false` 는 교착을 확실히 막지만, **동시 처리 기능 자체를 끈 것**이다.
버그를 고친 것이 아니라 버그가 있는 코드 경로로 들어가지 않게 피한 것이다.

- 처리량이 떨어진다. 두 작업을 동시에 하던 것을 하나씩 하게 된다.
- 동시 처리가 필요한 서비스라면 이 설정으로는 요구사항을 못 맞춘다.
- 락 획득 순서가 뒤집힌 코드는 그대로 남아 있다. 누군가 다시 `true` 로 켜면 같은 일이 난다.

임시 조치로는 타당하다. 멈춰서 아무 일도 못 하는 것보다 느리게라도 도는 편이 낫고,
무엇보다 **원인을 아는 상태에서 고른 선택**이기 때문이다.

### 4-4. 근본 해결 제안

4대 조건 중 무엇을 깨는 조치인지 같이 적었다.

1. **락 획득 순서를 통일한다 (순환 대기 제거).** 가장 표준적인 해법이다.
   모든 스레드가 자원을 정해진 순서(예: `Shared_Memory_A` → `Socket_Pool_B`)로만 집게 하면
   대기 관계에 고리가 생길 수 없다. 자원에 번호를 매기고 **낮은 번호부터** 잠그는 규칙을
   코드 규약으로 두면 된다. 동시 처리를 유지하면서 교착만 없앨 수 있다.
2. **타임아웃을 건다 (비선점 완화).** `lock.acquire(timeout=N)` 으로 바꿔 일정 시간 안에
   못 얻으면 **쥐고 있던 것을 모두 놓고 물러났다가 재시도**하게 한다.
   순서 통일이 어려운 구조일 때 쓰는 차선책이다. 다만 두 스레드가 같은 주기로 물러나면
   계속 충돌만 반복할 수 있으므로(라이브락) 재시도 간격에 임의성을 줘야 한다.
3. **두 자원을 한 번에 잠근다 (점유 대기 제거).** 필요한 락을 모두 확보한 뒤에만 작업을
   시작하고, 하나라도 못 얻으면 아무것도 쥐지 않는다. 쥔 채로 기다리는 상황이 사라진다.
   대신 자원 하나만 필요한 작업까지 기다리게 되어 전체 처리량은 떨어진다.
4. **관제에 무응답 감시를 넣는다.** 이번 장애에서 `monitor.sh` 의 프로세스·포트 점검은
   전부 `[OK]` 였다. 살아 있는 것과 일하고 있는 것은 다르므로,
   **로그 파일의 수정 시각이 N분 이상 갱신되지 않으면 경고**를 내거나
   `PROC_CPU` 와 `PROC_RSS` 가 연속해서 똑같은 값이면 경고를 내도록 해야
   이 상태를 자동으로 잡아낼 수 있다. 지금 구조로는 사람이 로그를 들여다봐야만 안다.
