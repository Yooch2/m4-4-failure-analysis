# 시스템 장애 분석 및 이슈 리포트

제공된 `agent-leak-app` 을 리눅스 환경에서 운영하며 발생한 **세 가지 장애**(메모리 누수 / CPU 과점유 /
교착상태)를 관제 데이터와 로그를 근거로 분석하고 GitHub Issue 형태의 기술 리포트로 정리한 결과물이다.

## 어디에 무엇이 있는지

| 물어볼 만한 것 | 설명 위치 | 직접 확인하는 법 |
|---|---|---|
| 메모리 누수는 어떻게 관측했나 | [리포트 1 - 2절](reports/issue-01-oom.md#2-evidence--logs-증거-자료) | `cat evidence/oom-before-256/monitor.log` |
| 왜 OS 가 아니라 앱이 죽였다고 보는가 | [리포트 1 - 2-2절](reports/issue-01-oom.md#2-evidence--logs-증거-자료) | `tail -8 evidence/oom-before-256/agent_app.log` |
| MEMORY_LIMIT 을 올리면 해결되나 | [리포트 1 - 4-3절](reports/issue-01-oom.md#4-workaround--verification-조치-및-검증) | `grep -c MemoryGuard evidence/oom-after-512/agent_app.log` → 0 |
| CPU 과점유는 어떻게 식별했나 | [리포트 2 - 2-2절](reports/issue-02-cpu.md#2-evidence--logs-증거-자료) | `cat evidence/cpu-before-90/top-ps-snapshot.txt` |
| 설정이 90% 인데 왜 52% 에서 죽나 | [리포트 2 - 3-1절](reports/issue-02-cpu.md#3-root-cause-analysis-원인-분석) | `grep 'CPU    \]' evidence/cpu-before-90/agent_app.log` |
| 앱은 52% 라는데 관제는 5% 인 이유 | [리포트 2 - 3-2절](reports/issue-02-cpu.md#3-root-cause-analysis-원인-분석) | `grep PROC_CPU evidence/cpu-before-90/monitor.log` |
| 관제가 CPU 를 제대로 재는 건 맞나 | [리포트 2 - 2-4절](reports/issue-02-cpu.md#2-evidence--logs-증거-자료) | 실부하 검증값 100.2% ([환경 문서 5절](docs/environment.md#5-관제-도구-monitorsh)) |
| 교착상태를 어떻게 진단했나 | [리포트 3 - 2-2절](reports/issue-03-deadlock.md#2-evidence--logs-증거-자료) | `cat evidence/deadlock-before-true/threads.txt` |
| 멈춘 것을 수치로 어떻게 보이나 | [리포트 3 - 2-3절](reports/issue-03-deadlock.md#2-evidence--logs-증거-자료) | `grep -o 'PROC_RSS:[0-9]*' evidence/deadlock-before-true/monitor.log \| sort -u` → 한 가지 |
| 교착 4대 조건 대조 | [리포트 3 - 3-2절](reports/issue-03-deadlock.md#3-root-cause-analysis-원인-분석) | — |
| 스케줄링 알고리즘 추론 (보너스) | [보너스 문서](docs/bonus-scheduling.md) | `grep 'Thread-' evidence/cpu-after-50/agent_app.log` |
| 실습 환경을 어떻게 만들었나 | [환경 문서](docs/environment.md) | `bin/` 의 두 스크립트 |
| 무엇을 못 했는지 | [아래 「한계와 솔직히 적어 둘 것」](#한계와-솔직히-적어-둘-것) | — |

## 저장소 구조

```
.
├── reports/                      장애 분석 리포트 3건 (미션 2절 산출물)
│   ├── issue-01-oom.md           메모리 누수 → MemoryGuard 강제 종료
│   ├── issue-02-cpu.md           CPU 과점유 → Watchdog SIGTERM
│   └── issue-03-deadlock.md      교착상태 → 무응답
├── docs/
│   ├── bonus-scheduling.md       보너스: 스케줄링 알고리즘 추론
│   └── environment.md            실습 환경 구성과 재현 방법
├── bin/
│   ├── monitor.sh                관제 스크립트 (선행 미션 m4-3 산출물 + 프로세스 단위 확장)
│   └── run-case.sh               장애 재현 러너
└── evidence/                     실행별 증거 원문 (7개 케이스)
    ├── oom-low-100/              MEMORY_LIMIT=100
    ├── oom-before-256/           MEMORY_LIMIT=256  (기본값, 장애 발생)
    ├── oom-after-512/            MEMORY_LIMIT=512  (조치 후)
    ├── cpu-before-90/            CPU_MAX_OCCUPY=90 (장애 발생)
    ├── cpu-after-50/             CPU_MAX_OCCUPY=50 (조치 후)
    ├── deadlock-before-true/     MULTI_THREAD_ENABLE=true  (장애 발생)
    └── deadlock-after-false/     MULTI_THREAD_ENABLE=false (조치 후)
```

각 케이스 폴더에는 `agent_app.log`(애플리케이션 로그), `monitor.log`(관제 로그),
`summary.txt`(기동 조건과 생존 시간)가 있고, 관측이 끝날 때까지 살아 있던 케이스에는
`threads.txt`(스레드 상태)가 추가로 있다.

## 미션 요구사항 대조

### 기능 요구 사항 (미션 4절)

| 요구사항 | 충족 위치 | 결과 |
|---|---|---|
| **1. 사전 준비** — 기동 조건 9가지 충족 | [환경 문서 3절](docs/environment.md#3-애플리케이션-기동-조건) | 부트 시퀀스 6단계 전부 `[OK]` |
| **2-①** `monitor.sh` 로 물리 메모리 증가 패턴 관측 | [리포트 1 - 2-1절](reports/issue-01-oom.md#2-evidence--logs-증거-자료) | `PROC_RSS` 79 → 279MB 선형 상승 |
| **2-②** 메모리 임계치 초과 강제 종료 핵심 로그 식별 | [리포트 1 - 2-2절](reports/issue-01-oom.md#2-evidence--logs-증거-자료) | `MemoryGuard` 2줄 + `SELF-TERMINATED` |
| **2-③** `MEMORY_LIMIT` 조정 후 생존 확인, Before/After 기록 | [리포트 1 - 4-2절](reports/issue-01-oom.md#4-workaround--verification-조치-및-검증) | 33초 → 150초 관측 중 종료 없음 |
| **3-①** 시스템 전체가 아닌 특정 프로세스의 CPU 급상승 구간 식별 | [리포트 2 - 2-1·2-2절](reports/issue-02-cpu.md#2-evidence--logs-증거-자료) | 앱 지표 5% → 52.41%, OS 지표는 5% 이하 |
| **3-②** 종료가 오류가 아닌 과점유 방지 정책임을 입증 | [리포트 2 - 2-1절](reports/issue-02-cpu.md#2-evidence--logs-증거-자료) | `WATCHDOG: INITIATING EMERGENCY ABORT (SIGTERM)` |
| **3-③** `CPU_MAX_OCCUPY` 조정 전후 비교 | [리포트 2 - 4-2절](reports/issue-02-cpu.md#4-workaround--verification-조치-및-검증) | 37초 종료 → 150초 생존, `Peak reached` 3회 |
| **4-①** PID 존재·무응답 상태 식별 | [리포트 3 - 2-1·2-3절](reports/issue-03-deadlock.md#2-evidence--logs-증거-자료) | PID 유지, 2분 57초 로그 0줄 |
| **4-②** 스레드 간 무한 대기를 논리적으로 증명 | [리포트 3 - 3-1절](reports/issue-03-deadlock.md#3-root-cause-analysis-원인-분석) | 점유·대기 관계가 고리를 이룸 |
| **4-③** `MULTI_THREAD_ENABLE` 조정 후 재현/회피 비교 | [리포트 3 - 4-2절](reports/issue-03-deadlock.md#4-workaround--verification-조치-및-검증) | 로그 42줄 정지 → 134줄 계속 |
| **4-④** 교착 4대 조건 학습 내용 반영 | [리포트 3 - 3-2·3-3절](reports/issue-03-deadlock.md#3-root-cause-analysis-원인-분석) | 4대 조건 각각에 로그 근거 대조 + 철학자 문제 비교 |

### 케이스별 필수 증거 (미션 3절)

미션이 최소 요건으로 못 박은 항목들이다. **하나씩 실제 파일로 대조했다.**

| 케이스 | 미션이 요구한 증거 | 이 저장소의 해당 파일 |
|---|---|---|
| **OOM** | `monitor.sh` 결과 (메모리 상승 수치) | [`evidence/oom-before-256/monitor.log`](evidence/oom-before-256/monitor.log) — 8개 표본, 79→279MB |
| | 종료 직전/직후 실행 로그 | [`evidence/oom-before-256/agent_app.log`](evidence/oom-before-256/agent_app.log) — `Memory limit exceeded` / `SELF-TERMINATED` |
| | `MEMORY_LIMIT` 변경 전후 비교 (최소 2회 실행) | **3회 실행**: [100](evidence/oom-low-100) / [256](evidence/oom-before-256) / [512](evidence/oom-after-512) |
| **CPU** | CPU 사용률 급상승 구간 (`top`/`ps`/관제) 캡처 | [`evidence/cpu-before-90/top-ps-snapshot.txt`](evidence/cpu-before-90/top-ps-snapshot.txt) + [`monitor.log`](evidence/cpu-before-90/monitor.log) |
| | 종료 로그 (`WATCHDOG… SIGTERM` 등) | [`evidence/cpu-before-90/agent_app.log`](evidence/cpu-before-90/agent_app.log) — `WATCHDOG: INITIATING EMERGENCY ABORT (SIGTERM)` |
| | `CPU_MAX_OCCUPY` 변경 전후 비교 | [90](evidence/cpu-before-90) ↔ [50](evidence/cpu-after-50) |
| **Deadlock** | PID 존재 증거 (`ps -ef \| grep …`) | [`evidence/deadlock-before-true/threads.txt`](evidence/deadlock-before-true/threads.txt) 1번 블록 |
| | CPU/MEM 변화 정체 증거 (`top -H` 또는 `ps -L`) | 같은 파일 2·3번 블록 (`ps -L`, `top -H`) + [`monitor.log`](evidence/deadlock-before-true/monitor.log) 50표본 |
| | 마지막 로그 지점 (`WAITING… BLOCKED`) | [`evidence/deadlock-before-true/agent_app.log`](evidence/deadlock-before-true/agent_app.log) 마지막 4줄 |
| | 스레드/락 대기 추론 근거 | [리포트 3 - 3-1절](reports/issue-03-deadlock.md#3-root-cause-analysis-원인-분석) 점유·대기 표 + `futex_do_wait` |

### 세 장애 한눈에 비교

| | 메모리 누수 | CPU 과점유 | 교착상태 |
|---|---|---|---|
| 트리거 | `MEMORY_LIMIT` ≤ 256 | `CPU_MAX_OCCUPY` > 50 | `MULTI_THREAD_ENABLE=true` |
| 생존 시간 | 33초 | 37초 | **죽지 않음 (무응답)** |
| 종료 주체 | 앱 자신 (MemoryGuard) | 앱 자신 (Watchdog) | 없음 |
| 종료 신호 | `Killed` (SIGKILL) | `Terminated` (SIGTERM) | — |
| 관제에서 보이는 것 | `PROC_RSS` 선형 상승 | `PROC_CPU` 5% 이하 (앱 지표와 괴리) | 모든 값 정체 |
| 관제 프로세스 점검 | 종료 후 `[FAIL]` | 종료 후 `[FAIL]` | **계속 `[OK]`** ← 감시 통과 |

마지막 줄이 중요하다. **교착상태만 관제를 통과한다.** 리포트 3의 4-4절에 무응답 감시를 제안한 이유다.

## 보너스 과제 — 스케줄링 알고리즘 추론

> 배움 포인트 (미션 5절): *"로그의 타임스탬프를 기반으로 프로세스 간 실행 순서와 교체 주기를
> 패턴화한다"*, *"도출된 패턴을 근거로 … Round-Robin, FCFS, Priority 중 무엇인지 논리적으로 추론한다"*,
> *"추론한 스케줄링 알고리즘의 기술적 장단점을 서술하고 어떤 성격의 서비스에 적합한지 분석"*

전문: **[docs/bonus-scheduling.md](docs/bonus-scheduling.md)**

| 미션이 요구한 것 | 구현·분석 위치 | 확인 명령 |
|---|---|---|
| 실행 순서와 교체 주기 패턴화 | [2-2절 구간별 간격 표](docs/bonus-scheduling.md#2-증거-자료) (15개 구간) | `grep 'Thread-' evidence/cpu-after-50/agent_app.log` |
| 알고리즘 역추론 | [3-3절 결론](docs/bonus-scheduling.md#3-패턴-분석-및-결론) | 선점 0회 / 등록 순서 / 소요 균등 |
| 장단점 서술 | [4-1·4-2절](docs/bonus-scheduling.md#4-fcfs-의-장단점과-적합한-아키텍처) | — |
| 적합한 아키텍처 분석 | [4-3절](docs/bonus-scheduling.md#4-fcfs-의-장단점과-적합한-아키텍처) | — |

**결론: FCFS (First-Come, First-Served)** — 근거 세 가지는 이렇다.

1. 한 스레드가 100% 를 마친 **뒤에야** 다음 스레드가 시작한다. 조건이 다른 실행 **3회 모두 선점 0회**.
2. 처리 순서가 `Registered Tasks: ['Thread-A', 'Thread-B', 'Thread-C']` 등록 순서 그대로다.
3. 작업당 소요가 216 / 219 / 223ms 로 균등해 우선순위 우대가 없다.

실제 측정값 (`evidence/cpu-after-50`):

```
Thread-A 소요: 216 ms
Thread-B 소요: 219 ms
Thread-C 소요: 223 ms
전체(A시작~All completed): 821 ms
C 대기(A시작->C시작): 542 ms
```

미션 5절의 예시 리포트는 Round-Robin 으로 결론 내지만 **"정답이 아니라 참고"** 라고 명시돼 있고,
실제 수집한 로그는 FCFS 를 가리킨다. 가상의 Round-Robin 로그와 실제 로그가 어떻게 다른지는
[3-1절](docs/bonus-scheduling.md#3-패턴-분석-및-결론)에서 나란히 비교했다.

## 재현 방법

환경 구성은 [docs/environment.md](docs/environment.md) 에 있다. 구성한 뒤 한 케이스는 이렇게 돌린다.

```bash
# run-case.sh <케이스이름> <MEMORY_LIMIT> <CPU_MAX_OCCUPY> <MULTI_THREAD_ENABLE> <최대관측초>
run-case.sh oom-before-256       256 50 false 120    # 메모리 누수 재현
run-case.sh cpu-before-90        512 90 false 120    # CPU 과점유 재현
run-case.sh deadlock-before-true 512 50 true  150    # 교착상태 재현
```

러너가 앱을 띄우고, 살아 있는 동안 `monitor.sh` 를 3초 간격으로 돌려 관제 로그를 쌓은 뒤
증거를 `evidence/<케이스이름>/` 에 남긴다.

## 한계와 솔직히 적어 둘 것

1. **물리 서버나 VM 이 아니라 컨테이너에서 했다.** 커널은 호스트와 공유하므로
   `systemctl`, `dmesg` 같은 것을 쓸 수 없다. 리포트 1 에서 "커널 OOM Killer 가 아니다"를
   `dmesg` 로 직접 확인하지 못하고, **애플리케이션 로그에만 종료 사유가 있다는 간접 근거**로 판단했다.
2. **x86-64 바이너리를 Apple Silicon 에서 Rosetta 변환으로 돌렸다.** 스레드와 락은 실제 리눅스 커널
   기능을 쓰므로 교착 분석에는 영향이 없다고 보지만, CPU 시간 계측에 변환 비용이 섞였을 가능성은 있다.
   다만 이 사건의 CPU 점유가 **애초에 5% 이하**여서 결론(앱이 실제로 CPU 를 태우지 않는다)이
   바뀔 여지는 없다고 판단했다.
3. **`Thread-A/B/C` 가 실제 OS 스레드였는지 확인하지 못했다.** 그 구간이 821ms 로 짧아
   3초 간격 관제로는 표본이 잡히지 않았다. 보너스 문서 3-4절에 적었다.
4. **교착상태를 `kill` 외의 방법으로 풀어 보지는 않았다.** `gdb` 로 스레드 스택을 떠서
   어느 코드 줄에서 락을 잡았는지까지 확인하면 근거가 더 강해지는데,
   미션이 "바이너리 디컴파일 및 리버스 엔지니어링 금지"를 명시해 하지 않았다.
   `WCHAN` 과 로그까지로 멈췄다.
5. **근본 해결 제안은 전부 코드 수정 제안이고 실제로 고쳐 보지 못했다.** 제공된 것이 빌드된
   바이너리뿐이라 소스를 고칠 수 없다. 리포트 4-4절의 제안은 검증되지 않은 것이다.
6. **관제 로그의 수집 간격이 3초다.** 메모리는 3초마다 25MB 씩 늘어 표본이 충분했지만,
   짧게 튀는 부하였다면 놓쳤을 간격이다. 종료 직전 마지막 표본과 실제 종료 시각 사이에도
   최대 3초의 공백이 있다.
