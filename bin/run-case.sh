#!/bin/bash
# 장애 재현 1회를 돌리고 증거를 모은다.
#
# 쓰는 법: run-case.sh <케이스이름> <MEMORY_LIMIT> <CPU_MAX_OCCUPY> <MULTI_THREAD_ENABLE> <최대관측초>
#
# 하는 일: 대상 앱을 그 환경변수로 띄우고, 살아 있는 동안 monitor.sh 를 3초 간격으로 돌려
#          관제 로그를 쌓은 뒤, 앱 로그·관제 로그·프로세스 상태를 케이스 폴더에 보존한다.
#
# 앱을 절대 경로로 띄우는 이유: /proc/<pid>/cmdline 에는 실행할 때 쓴 문자열이 그대로 들어간다.
#   ./agent-app-leak 으로 띄우면 cmdline 도 상대 경로가 되어 monitor.sh 의 경로 패턴에 걸리지 않는다.
set -u

NAME="$1"; MEM="$2"; CPU="$3"; THR="$4"; MAX="${5:-120}"
AH=/home/agent-admin/agent-app
LOGDIR=/var/log/agent-app
OUT="$LOGDIR/evidence/$NAME"

mkdir -p "$OUT"
: > "$LOGDIR/agent_app.log"
: > "$LOGDIR/monitor.log"
: > "$LOGDIR/monitor-warn.log"

echo "[run-case] $NAME  MEMORY_LIMIT=$MEM CPU_MAX_OCCUPY=$CPU MULTI_THREAD_ENABLE=$THR"
START=$(date '+%Y-%m-%d %H:%M:%S')

# 앱 기동.
#   setsid : docker exec 세션이 끝나도 프로세스가 남게 세션을 떼어 놓는다.
#   script : 앱에 가짜 터미널(pty)을 물린다. 출력이 파일로 바로 가면 파이썬 표준 출력이
#            블록 버퍼링이 되어, 강제 종료될 때 버퍼에 남아 있던 마지막 줄들이 통째로 사라진다.
#            실제로 이 때문에 종료 선언 줄(SELF-TERMINATED / WATCHDOG)이 로그에서 빠졌다.
#            pty 를 물리면 줄 단위로 흘러나와 종료 직전 줄까지 남는다.
env MEMORY_LIMIT="$MEM" CPU_MAX_OCCUPY="$CPU" MULTI_THREAD_ENABLE="$THR" \
    setsid script -qec "$AH/agent-app-leak" /dev/null > "$LOGDIR/agent_app.log" 2>&1 &

# 부트 시퀀스가 끝날 때까지 기다린다 (대략 3초)
sleep 4
PID="$(pgrep -u agent-admin -f "$AH/agent-app-leak" | head -n 1)"
echo "[run-case] PID=$PID"

ELAPSED=0
while [ "$ELAPSED" -lt "$MAX" ]; do
    kill -0 "$PID" 2>/dev/null || { echo "[run-case] 프로세스 종료 감지 (경과 ${ELAPSED}s)"; break; }
    "$AH/bin/monitor.sh" > /dev/null 2>&1      # 내부에서 1초를 쓴다
    sleep 2
    ELAPSED=$((ELAPSED + 3))
done

END=$(date '+%Y-%m-%d %H:%M:%S')
ALIVE=no
kill -0 "$PID" 2>/dev/null && ALIVE=yes

# 관측이 끝났는데도 살아 있으면 스레드 상태를 떠 둔다. 교착상태 진단의 증거다.
if [ "$ALIVE" = yes ]; then
    {
      echo "### ps -ef | grep agent  (PID 존재 증거)"
      ps -ef | grep [a]gent-app-leak
      echo
      echo "### ps -L -p $PID  (스레드별 상태. S=대기, R=실행)"
      ps -L -o pid,tid,stat,pcpu,time,wchan:20,comm -p "$PID"
      echo
      echo "### top -H -b -n 1 -p $PID  (스레드별 CPU)"
      top -H -b -n 1 -p "$PID" | tail -n 15
      echo
      echo "### /proc/$PID/status 발췌"
      grep -E '^(State|Threads|VmRSS):' "/proc/$PID/status"
    } > "$OUT/threads.txt" 2>&1
fi

# 증거 보존. script 가 물린 pty 때문에 줄 끝에 CR 이 붙으므로 떼어 낸다.
tr -d '\r' < "$LOGDIR/agent_app.log" > "$OUT/agent_app.log"
cp "$LOGDIR/monitor.log"   "$OUT/monitor.log"
{
  echo "case      : $NAME"
  echo "env       : MEMORY_LIMIT=$MEM CPU_MAX_OCCUPY=$CPU MULTI_THREAD_ENABLE=$THR"
  echo "pid       : $PID"
  echo "start     : $START"
  echo "end       : $END"
  echo "observed  : ${ELAPSED}s (limit ${MAX}s)"
  echo "alive_end : $ALIVE"
} > "$OUT/summary.txt"
cat "$OUT/summary.txt"
