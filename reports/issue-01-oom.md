# [Bug] 메모리 누수 - 실행 33초 만에 MemoryGuard 가 프로세스를 강제 종료함

> 재현 환경과 측정 방법은 [docs/environment.md](../docs/environment.md) 에 있다.
> 이 리포트의 증거 원문: [`evidence/oom-low-100`](../evidence/oom-low-100) · [`evidence/oom-before-256`](../evidence/oom-before-256) · [`evidence/oom-after-512`](../evidence/oom-after-512)

## 1. Description (현상 설명)

`agent-leak-app` 을 기본 설정(`MEMORY_LIMIT=256`)으로 띄우면 **33초 만에 프로세스가 사라진다.**
터미널에는 `>>> [SYSTEM] SELF-TERMINATED (Memory Limit Exceeded) <<<` 가 찍히고 셸이 `Killed` 를 보고한다.

| 항목 | 값 |
|---|---|
| 발생 시각 | 2026-12-20 01:02:17 기동 → 01:02:50 종료 |
| 조건 | `MEMORY_LIMIT=256`, `CPU_MAX_OCCUPY=50`, `MULTI_THREAD_ENABLE=false` |
| 생존 시간 | 33초 |
| 종료 방식 | 애플리케이션이 자기 자신에게 SIGKILL (셸 보고: `Killed`) |

재현율은 100% 다. 같은 조건으로 돌릴 때마다 같은 지점에서 끝난다.
종료 전까지 응답은 정상이고 CPU 도 한가하다. **메모리만 올라간다.**

## 2. Evidence & Logs (증거 자료)

### 2-1. 관제 로그 — 물리 메모리가 선형으로 오른다

`monitor.sh` 를 3초 간격으로 돌려 받은 기록이다. `PROC_RSS` 가 대상 프로세스가 실제로 붙잡고 있는
물리 메모리이고, `PROC_CPU` 는 같은 프로세스의 CPU 점유율이다.

```
[2026-12-20 01:02:23] PROCESS:agent-app-leak PID:18718 CPU:0.3% MEM:10.5% DISK_USED:3% PROC_CPU:1.0% PROC_RSS:79MB
[2026-12-20 01:02:26] PROCESS:agent-app-leak PID:18718 CPU:0.9% MEM:11.1% DISK_USED:3% PROC_CPU:1.0% PROC_RSS:104MB
[2026-12-20 01:02:30] PROCESS:agent-app-leak PID:18718 CPU:0.5% MEM:11.5% DISK_USED:3% PROC_CPU:0.0% PROC_RSS:129MB
[2026-12-20 01:02:34] PROCESS:agent-app-leak PID:18718 CPU:0.2% MEM:11.8% DISK_USED:3% PROC_CPU:0.0% PROC_RSS:154MB
[2026-12-20 01:02:37] PROCESS:agent-app-leak PID:18718 CPU:0.6% MEM:11.9% DISK_USED:3% PROC_CPU:0.0% PROC_RSS:179MB
[2026-12-20 01:02:41] PROCESS:agent-app-leak PID:18718 CPU:0.6% MEM:12.4% DISK_USED:3% PROC_CPU:0.0% PROC_RSS:229MB
[2026-12-20 01:02:44] PROCESS:agent-app-leak PID:18718 CPU:0.5% MEM:13.1% DISK_USED:3% PROC_CPU:0.0% PROC_RSS:254MB
[2026-12-20 01:02:48] PROCESS:agent-app-leak PID:18718 CPU:0.2% MEM:13.3% DISK_USED:3% PROC_CPU:0.0% PROC_RSS:279MB
```

읽는 법:

- **`PROC_RSS` 가 79MB → 279MB 로 25초 동안 거의 직선으로 오른다.** 쓰고 반납하는 패턴이 아니라
  한 방향으로만 쌓인다. 중간에 줄어든 적이 한 번도 없다.
- **`PROC_CPU` 는 줄곧 0~1% 다.** 계산이 무거워서 생긴 문제가 아니라는 뜻이다.
- 시스템 전체 `MEM` 은 10.5% → 13.3%, 겨우 2.8%p 움직였다. 이 서버는 메모리가 7.7GB 라
  **279MB 가 쌓여도 전체 사용률로는 티가 나지 않는다.** 전체 지표만 보고 있었으면 못 잡았을 장애다.

### 2-2. 애플리케이션 로그 — 종료 직전과 직후

```
2026-12-20 01:02:49,702 [INFO] [MemoryWorker] Current Heap: 275MB
2026-12-20 01:02:49,703 [CRITICAL] [MemoryGuard] Memory limit exceeded (275MB >= 256MB) / (Recommend Over 256MB)
2026-12-20 01:02:49,703 [CRITICAL] [MemoryGuard] Self-terminating process 18718 to prevent system instability.


>>> [SYSTEM] SELF-TERMINATED (Memory Limit Exceeded) <<<

Killed
```

세 가지를 확인할 수 있다.

1. `[MemoryWorker]` 가 3초마다 25MB 씩 힙을 늘린다. 반납 로그는 한 줄도 없다.
2. 275MB 가 임계치 256MB 를 넘은 **그 순간** `[MemoryGuard]` 가 끼어든다.
3. 종료 주체가 OS 가 아니라 **애플리케이션 자신**이다. `Self-terminating process 18718` 라고
   스스로 밝히고, 셸이 받은 신호는 `Killed`(SIGKILL)다.

> 리눅스 커널의 OOM Killer 가 죽인 것이 아니다. 커널이 개입했다면 `dmesg` 에
> `Out of memory: Killed process ...` 가 남고 종료 사유도 커널이 기록한다. 여기서는 그 기록이 없고
> 애플리케이션 로그에만 사유가 있다. 즉 **애플리케이션 내부 보호 정책이 먼저 작동한 것**이다.

### 2-3. 임계치를 바꿔 가며 3회 실행

| `MEMORY_LIMIT` | 생존 시간 | 종료 시점 Heap | 종료 여부 | 관제 `PROC_RSS` 최대 |
|---|---|---|---|---|
| 100MB | **12초** | 100MB | `SELF-TERMINATED` | 104MB |
| 256MB (기본) | **33초** | 275MB | `SELF-TERMINATED` | 279MB |
| 512MB | **150초 관측 중 종료 없음** | — (최대 525MB) | 생존 | 529MB |

임계치를 낮추면 더 빨리, 올리면 더 늦게 죽는다. **생존 시간이 임계치에 비례한다**는 것은
누수 속도가 일정하다는 뜻이고(25MB / 3초), 실제로 세 번 모두 같은 기울기였다.

## 3. Root Cause Analysis (원인 분석)

### 3-1. 무엇이 문제인가

`[MemoryWorker]` 가 주기적으로 만든 데이터를 **힙에 쌓아 두기만 하고 놓아주지 않는다.**
파이썬은 참조 카운트로 메모리를 회수하는데, 만든 객체를 리스트 같은 컨테이너에 계속 넣으면
참조가 남아 있어 가비지 컬렉터가 가져가지 못한다. 전형적인 메모리 누수다.

근거는 세 가지다.

- 증가량이 **25MB 로 정확히 일정하다.** 사용량에 따라 변하는 캐시라면 이렇게 규칙적이지 않다.
- 줄어드는 구간이 한 번도 없다. 해제 경로 자체가 없다는 뜻이다.
- CPU 는 0~1% 다. 일이 많아서 메모리를 많이 쓰는 상황이 아니다.

### 3-2. 왜 이런 식으로 죽는가 (OS 동작 원리)

프로세스가 메모리를 요청하면 커널은 가상 주소 공간에 영역을 잡아 주고, 실제로 그 주소에
쓰기를 할 때 물리 페이지를 붙인다. 이렇게 **실제로 물리 메모리에 올라간 양이 RSS**(Resident Set Size)다.
관제 로그의 `PROC_RSS` 가 이 값이고, 애플리케이션이 말하는 `Current Heap` 과 4MB 안쪽으로 맞아떨어진다
(275MB vs 279MB). 둘이 일치한다는 것은 할당만 해 놓고 안 쓰는 게 아니라 **진짜로 쓰고 있다**는 뜻이다.

이대로 두면 물리 메모리가 바닥나고, 커널은 스왑으로 밀어내기 시작한다. 디스크는 메모리보다
수백 배 느리므로 이 순간부터 시스템 전체가 느려진다. 더 가면 커널 OOM Killer 가
**점수가 가장 높은 프로세스를 골라** 죽이는데, 그 대상이 누수를 낸 당사자가 아니라
하필 메모리를 많이 쓰던 데이터베이스일 수도 있다. 장애가 엉뚱한 곳에서 터지는 것이다.

`MemoryGuard` 는 그 지경이 되기 전에 **자기가 먼저 죽는 쪽**을 고른 장치다.
로그의 `to prevent system instability` 가 그 의도다. 한 프로세스가 죽는 것과
시스템 전체가 흔들리는 것 중 전자를 택한 설계다.

## 4. Workaround & Verification (조치 및 검증)

### 4-1. 조치

환경변수 `MEMORY_LIMIT` 을 256 에서 **512** 로 올려 다시 띄웠다.
검증은 재현 러너로 돌렸고, 러너가 그 값을 환경변수로 주입해 기동한다.

```bash
run-case.sh oom-after-512 512 50 false 150
#            케이스이름     ^MEMORY_LIMIT
```

상시 적용한다면 `~/.agent_env` 의 `export MEMORY_LIMIT=256` 을 `512` 로 바꾸면 된다.

### 4-2. Before & After

| | Before (`MEMORY_LIMIT=256`) | After (`MEMORY_LIMIT=512`) |
|---|---|---|
| 생존 시간 | 33초 | **150초 관측 중 종료 없음** |
| `MemoryGuard` 개입 | 2줄 (경고 + 자체 종료) | **0줄** |
| 종료 로그 | `SELF-TERMINATED (Memory Limit Exceeded)` | 없음 |
| 메모리 거동 | 79 → 279MB 단조 증가 후 종료 | 54 → 529MB 상승 후 **회수, 2회 반복** |
| 관제 샘플 수 | 8개 | 50개 |

After 의 관제 로그에서 메모리가 회수되는 순간이다.

```
[2026-12-20 01:04:58] PROCESS:agent-app-leak PID:19121 CPU:0.6% MEM:17.0% DISK_USED:3% PROC_CPU:1.0% PROC_RSS:529MB
[2026-12-20 01:05:02] PROCESS:agent-app-leak PID:19121 CPU:1.9% MEM:11.4% DISK_USED:3% PROC_CPU:0.0% PROC_RSS:79MB
```

같은 시각 애플리케이션 로그다.

```
2026-12-20 01:05:01,382 [INFO] [System] Memory Cache Flushed. Process Stabilized.

>>> [SYSTEM] MEMORY RECOVERED (Cache Cleared) <<<
```

529MB 까지 오른 뒤 캐시를 비우고 79MB 로 떨어져 다시 오르기 시작한다. 톱니 모양이 되고,
관측하는 동안 이 주기가 2회 돌았다. 종료는 없었다.

### 4-3. 이 조치의 성격 — 고친 게 아니라 가린 것이다

**숫자만 보고 "해결됐다"고 쓰면 안 되는 사례다.** 확인해 보니 `MEMORY_LIMIT=512` 에서는
`MemoryGuard` 가 **아예 한 번도 돌지 않았다**(로그 0줄). 생존 시간이 늘어난 게 아니라
감시 장치가 꺼진 것에 가깝다.

기동 직후 「Resource Check」 블록을 보면 이유가 보인다.

Before (`MEMORY_LIMIT=256`) 의 기동 로그:

```
 [ MEMORY ] Limit: 256MB 		[ WARNING: Recommend Over 256MB ]
```

After (`MEMORY_LIMIT=512`) 의 기동 로그:

```
 [ MEMORY ] Limit: 512MB 		[ OK ]
```

이 애플리케이션은 **부팅할 때 설정을 평가해서 어떤 동작을 할지 고른다.** 256 이하면
누수 시나리오로 들어가 `MemoryGuard` 가 지키고, 512 면 정상 판정을 받아 다른 경로로 간다
(자세한 규칙은 [docs/environment.md 4절](../docs/environment.md#4-환경변수-조합이-시나리오를-고른다)).

그래서 정확히 말하면 이렇다.

- 누수 자체는 **그대로 있다.** After 에서도 메모리는 여전히 25MB / 3초로 쌓였고 529MB 까지 갔다.
- 달라진 건 **525MB 부근에서 캐시를 비우는 루틴이 돈다**는 것뿐이다.
- 그 루틴이 터지는 지점이 임계치보다 아래에 있는 동안만 살아 있는 것이고,
  누수 속도가 빨라지거나 상한이 올라가면 같은 장애가 다시 난다.
- `MEMORY_LIMIT` 범위는 50~512 라 **더 올릴 자리도 없다.**

운영에서는 재배포 전까지 버티는 임시 조치로만 쓸 수 있다.

### 4-4. 근본 해결 제안

1. **누적 자료구조를 들어낸다.** `[MemoryWorker]` 가 만든 데이터를 담아 두는 컨테이너를 찾아,
   처리가 끝난 항목을 `del` / `pop` 으로 지우거나 애초에 담지 않게 고친다.
   길이 상한이 필요하면 `collections.deque(maxlen=N)` 처럼 **자동으로 오래된 것이 밀려나는 자료구조**를 쓴다.
2. **캐시가 목적이라면 참조 방식을 바꾼다.** 캐시 때문에 들고 있어야 한다면
   `weakref` 나 `functools.lru_cache(maxsize=...)` 처럼 상한이 있는 구조로 바꿔
   메모리 압박 때 회수될 수 있게 한다.
3. **관제에 증가 추세 경보를 넣는다.** 지금 `monitor.sh` 는 순간값만 본다.
   `PROC_RSS` 가 N회 연속 증가하기만 하고 한 번도 줄지 않으면 경고를 내도록 하면,
   프로세스가 죽기 전에 사람이 먼저 안다. 임계치 초과 경보는 이미 늦은 시점이다.
4. **임계치는 관측값에 맞춰 정한다.** 정상 동작에 필요한 작업 세트가 얼마인지 먼저 재고,
   거기에 여유를 둔 값으로 `MEMORY_LIMIT` 을 잡는다. 지금처럼 "죽지 않을 때까지 올리는" 방식은
   누수를 덮을 뿐이다.
