#!/bin/bash
# Notchi Hook - forwards Claude Code events to Notchi app via Unix socket

SOCKET_PATH="$HOME/Library/Application Support/Notchi/notchi.sock"

# Exit silently if socket doesn't exist (app not running)
[ -S "$SOCKET_PATH" ] && [ -O "$SOCKET_PATH" ] || exit 0
export NOTCHI_SOCKET_PATH="$SOCKET_PATH"

# Parse input and send to socket using Python
/usr/bin/python3 -I -c "
import json
import os
import socket
import sys

try:
    input_data = json.load(sys.stdin)
except:
    sys.exit(0)

if os.environ.get('DEVIN_PROJECT_DIR') and not input_data.get('transcript_path'):
    sys.exit(0)

hook_event = input_data.get('hook_event_name', '')

status_map = {
    'UserPromptSubmit': 'processing',
    'PreCompact': 'compacting',
    'SessionStart': 'waiting_for_input',
    'SessionEnd': 'ended',
    'PreToolUse': 'running_tool',
    'PostToolUse': 'processing',
    'PostToolUseFailure': 'error',
    # Claude Code normally asks custom questions through PreToolUse; keep
    # PermissionRequest for compatibility with observed/beta event shapes.
    'PermissionRequest': 'waiting_for_input',
    'Stop': 'waiting_for_input',
    'SubagentStart': 'running_tool',
    'SubagentStop': 'waiting_for_input'
}

output = {
    'provider': 'claude',
    'session_id': input_data.get('session_id', ''),
    'transcript_path': input_data.get('transcript_path', ''),
    'cwd': input_data.get('cwd', ''),
    'event': hook_event,
    'status': input_data.get('status', status_map.get(hook_event, 'unknown')),
    'pid': None,
    'tty': None,
    'permission_mode': input_data.get('permission_mode', 'default')
}

# Which Claude account (config dir) fired this. Sent verbatim: Claude Code names each account's
# keychain item after this exact string. Unset or empty means the default account.
claude_config_dir = os.environ.get('CLAUDE_CONFIG_DIR')
if claude_config_dir:
    output['claude_config_dir'] = claude_config_dir

# Only these events read the process table; every other event skips ps and the subprocess import.
PROCESS_CONTEXT_EVENTS = ('SessionStart', 'UserPromptSubmit', 'PermissionRequest')
PROCESS_ID_EVENTS = ('SessionStart', 'UserPromptSubmit')
PRINT_MODE_FLAGS = ('-p', '--print')
# Print-mode detection depends on this read, so allow a loaded machine time to answer; a timeout
# would count a headless agent as interactive.
PROCESS_TABLE_TIMEOUT_SECONDS = 3
# Bulky tool input (file contents, diffs) is cut; notchi only shows short fields, and reads command in full.
MAX_TOOL_INPUT_TEXT = 2000
UNTRIMMED_TOOL_INPUT_KEYS = ('command',)
WHOLE_TOOL_INPUT_TOOLS = ('AskUserQuestion',)

def process_table():
    import subprocess
    try:
        ps_output = subprocess.check_output(
            ['/bin/ps', '-axo', 'pid=,ppid=,command='],
            text=True,
            timeout=PROCESS_TABLE_TIMEOUT_SECONDS,
        )
    except Exception:
        return {}

    table = {}
    for line in ps_output.splitlines():
        parts = line.strip().split(None, 2)
        if len(parts) < 3 or not parts[0].isdigit() or not parts[1].isdigit():
            continue

        tokens = parts[2].split()
        argv0 = os.path.basename(tokens[0]).lower() if tokens else ''
        table[int(parts[0])] = {
            'ppid': int(parts[1]),
            'argv0': argv0,
            'tokens': tokens,
        }

    return table

def is_interactive(processes):
    # The hook shell's parent and grandparent: the agent, or a shell it wrapped the hook in.
    hook_shell = processes.get(os.getppid())
    pid = hook_shell['ppid'] if hook_shell else None
    for _ in range(2):
        info = processes.get(pid)
        if info is None:
            break
        if any(token in PRINT_MODE_FLAGS for token in info['tokens']):
            return False
        pid = info['ppid']
    return True

def claude_process_id(processes):
    pid = os.getppid()
    visited = set()

    for _ in range(8):
        if pid in visited:
            break

        visited.add(pid)
        info = processes.get(pid)
        if info is None:
            break

        argv0 = info['argv0']
        if argv0 in ('claude', 'claude-code'):
            return pid

        if info['ppid'] <= 1 or info['ppid'] == pid:
            break

        pid = info['ppid']

    return None

process_table_read = False
if hook_event in PROCESS_CONTEXT_EVENTS:
    processes = process_table()
    process_table_read = bool(processes)
    output['interactive'] = is_interactive(processes)
    if hook_event in PROCESS_ID_EVENTS:
        process_id = claude_process_id(processes)
        if process_id:
            output['claude_process_id'] = process_id

# Pass user prompt directly for UserPromptSubmit
if hook_event == 'UserPromptSubmit':
    prompt = input_data.get('prompt', '')
    if prompt:
        output['user_prompt'] = prompt

tool = input_data.get('tool_name', '')
if tool:
    output['tool'] = tool

tool_id = input_data.get('tool_use_id', '')
if tool_id:
    output['tool_use_id'] = tool_id

def trimmed_tool_input(value):
    if isinstance(value, str):
        return value[:MAX_TOOL_INPUT_TEXT]
    if isinstance(value, list):
        return [trimmed_tool_input(item) for item in value]
    if isinstance(value, dict):
        return {
            key: item if key in UNTRIMMED_TOOL_INPUT_KEYS else trimmed_tool_input(item)
            for key, item in value.items()
        }
    return value

tool_input = input_data.get('tool_input', {})
if tool_input:
    # Permission and question answers echo the input back to Claude, so those stay whole.
    if hook_event in ('PreToolUse', 'PostToolUse', 'PostToolUseFailure') and tool not in WHOLE_TOOL_INPUT_TOOLS:
        tool_input = trimmed_tool_input(tool_input)
    output['tool_input'] = tool_input

# Subagent events share the parent's session_id; agent_id is what tells them apart. agent_type
# alone also appears when the main session runs as an --agent, so it only travels with an id.
def text_or_none(value):
    return value if isinstance(value, str) and value else None

agent_id = text_or_none(input_data.get('agent_id'))
if agent_id:
    output['agent_id'] = agent_id
    agent_type = text_or_none(input_data.get('agent_type'))
    if agent_type:
        output['agent_type'] = agent_type

SUBAGENT_SPAWN_TOOLS = ('Agent', 'Task')
if hook_event == 'PostToolUse' and tool in SUBAGENT_SPAWN_TOOLS:
    tool_response = input_data.get('tool_response')
    spawned_agent_id = text_or_none(tool_response.get('agentId')) if isinstance(tool_response, dict) else None
    if spawned_agent_id:
        output['spawned_agent_id'] = spawned_agent_id

# T3 Code runs each delegate as an agent session of its own; the thread id is all that ties it to
# the chat that started it.
t3_thread_id = text_or_none(os.environ.get('T3CODE_THREAD_ID'))
if t3_thread_id:
    output['t3_thread_id'] = t3_thread_id

# The Rex pane the agent's terminal is in.
rex_pane_id = text_or_none(os.environ.get('REX_BLOCK'))
if rex_pane_id:
    output['rex_pane_id'] = rex_pane_id

T3_DELEGATE_TOOL = 'mcp__t3-code__delegate_task'
# How deep the result is searched. The deepest shape seen in the wild is a dict holding a list of text
# blocks whose text is the JSON, five levels down.
T3_DELEGATE_RESULT_DEPTH = 6

def t3_delegated_thread_id(response, depth=T3_DELEGATE_RESULT_DEPTH):
    # The shape of an MCP tool's result isn't documented: the JSON has been seen as text, and may
    # come as a dict or as a list of text blocks.
    if depth == 0:
        return None
    if isinstance(response, str):
        try:
            return t3_delegated_thread_id(json.loads(response), depth - 1)
        except ValueError:
            return None
    if isinstance(response, list):
        for item in response:
            found = t3_delegated_thread_id(item, depth - 1)
            if found:
                return found
        return None
    if isinstance(response, dict):
        found = text_or_none(response.get('childThreadId'))
        if found:
            return found
        for key in ('structuredContent', 'content', 'text'):
            found = t3_delegated_thread_id(response.get(key), depth - 1)
            if found:
                return found
    return None

if hook_event == 'PostToolUse' and tool == T3_DELEGATE_TOOL:
    delegated_thread_id = t3_delegated_thread_id(input_data.get('tool_response'))
    if delegated_thread_id:
        output['t3_delegated_thread_id'] = delegated_thread_id

# Stop lists the subagents still running, so notchi can drop any whose SubagentStop it missed.
background_tasks = input_data.get('background_tasks')
if hook_event == 'Stop' and isinstance(background_tasks, list):
    output['running_subagents'] = [
        {
            'id': task['id'],
            'agent_type': text_or_none(task.get('agent_type')),
            'description': text_or_none(task.get('description')),
        }
        for task in background_tasks
        if isinstance(task, dict) and task.get('type') == 'subagent' and text_or_none(task.get('id'))
    ]

permission_suggestions = input_data.get('permission_suggestions', [])
if permission_suggestions:
    output['permission_suggestions'] = permission_suggestions

def should_wait_for_response():
    # Without the process table a headless agent can't be ruled out, and waiting would stall it
    # for minutes; not waiting just leaves the prompt to Claude.
    return hook_event == 'PermissionRequest' and process_table_read and output.get('interactive', True)

try:
    sock = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
    sock.connect(os.environ['NOTCHI_SOCKET_PATH'])
    sock.sendall(json.dumps(output).encode())
    if should_wait_for_response():
        sock.shutdown(socket.SHUT_WR)
        sock.settimeout(290)
        response_chunks = []
        while True:
            chunk = sock.recv(4096)
            if not chunk:
                break
            response_chunks.append(chunk)
        if response_chunks:
            sys.stdout.write(b''.join(response_chunks).decode())
            sys.stdout.flush()
    sock.close()
except:
    pass
"

exit 0
