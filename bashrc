#!/bin/bash

# Helper function.
function _joinrel {
  local base="$1"
  local rel="$2"

  if [ -z "${rel}" ]; then
    echo "${base}"
  elif [[ "${rel}" == /* ]] ; then
    echo "${rel}"
  else
    echo "${base%/}/${rel}"
  fi
}

# Default development root directory.  Override in bash setup to move.
export SANDBOXES_ROOT=${SANDBOXES_ROOT:-~/sand}

#
# Locations: a directory under SANDBOXES_ROOT that holds an empty '.location'
# file groups sandboxes by where they belong (GarrettHall/, HartmanHut/,
# HartmanHut/Kitchen/, ...). Locations can nest. Every other directory is a
# sandbox. A sandbox is named by its path under SANDBOXES_ROOT, or by any
# trailing part of that path that matches only it ('street_sign',
# 'GarrettHall/street_sign').
#

# Print the path of every sandbox under SANDBOXES_ROOT, one per line,
# relative to it.
function sandbox_list {
  local rel="${1}"
  local dir
  local sub

  for dir in "${SANDBOXES_ROOT}/${rel}"*/; do
    [ -d "${dir}" ] || continue
    sub="${dir#"${SANDBOXES_ROOT}/"}"
    sub="${sub%/}"
    if [ -e "${dir}.location" ]; then
      sandbox_list "${sub}/"
    else
      echo "${sub}"
    fi
  done
}

# Print the sandbox paths a name could mean: the sandbox with exactly that
# path if there is one, otherwise every sandbox whose path ends in the name.
function sandbox_matches {
  local name="${1%/}"
  local path
  local matches=()

  [ -n "${name}" ] || return 1

  while IFS= read -r path; do
    if [ "${path}" = "${name}" ]; then
      echo "${path}"
      return 0
    fi
    [[ "${path}" == */"${name}" ]] && matches+=("${path}")
  done < <(sandbox_list)

  [ ${#matches[@]} -gt 0 ] || return 1
  printf '%s\n' "${matches[@]}"
}

# Print the path of the one sandbox a name means. Fails if none or several.
function sandbox_resolve {
  local matches=()

  mapfile -t matches < <(sandbox_matches "${1}")
  [ ${#matches[@]} -eq 1 ] || return 1
  echo "${matches[0]}"
}

function sandbox_exists {
  sandbox_resolve "${1}" > /dev/null
}

# Print the shortest name that means only this sandbox path.
function sandbox_short_name {
  local path="${1}"
  local name="${path##*/}"
  local rest="${path%/*}"

  while [ "$(sandbox_resolve "${name}")" != "${path}" ]; do
    [ "${rest}" != "${path}" ] || break
    name="${rest##*/}/${name}"
    [ "${rest}" = "${rest%/*}" ] && break
    rest="${rest%/*}"
  done
  echo "${name}"
}

function g {
  # Try to enter a sandbox.
  if [ -z "${1}" ]; then
    echo 'Which sandbox do you want to enter?'
    return 1
  fi

  local matches=()
  mapfile -t matches < <(sandbox_matches "${1}")

  if [ ${#matches[@]} -eq 0 ]; then
    echo "No sandbox named '${1}' in ${SANDBOXES_ROOT}."
    return 1
  fi

  if [ ${#matches[@]} -gt 1 ]; then
    echo "'${1}' could be any of these; give more of the path:"
    printf '  %s\n' "${matches[@]}"
    return 1
  fi

  local name
  name="$(sandbox_short_name "${matches[0]}")"
  shift

  if [ $# -eq 0 ]; then
    # Create a nested inner bash instance with SANDBOX set.
    SANDBOX="${name}" bash
  else
    # Run one command inside the sandbox, then exit with its status.
    # -i makes bash read ~/.bashrc, which sets up the sandbox. Arguments
    # are re-quoted so they reach the command exactly as given.
    SANDBOX="${name}" bash -ic "$(printf '%q ' "$@")"
  fi
}

_g()
{
  local cur="${COMP_WORDS[COMP_CWORD]}"
  local opts=()

  # After the sandbox name, complete a command and its arguments.
  if [ "${COMP_CWORD}" -gt 1 ]; then
    if declare -F _command_offset >& /dev/null; then
      _command_offset 2
    elif [ "${COMP_CWORD}" -eq 2 ]; then
      COMPREPLY=( $(compgen -c -- "${cur}") )
    else
      COMPREPLY=( $(compgen -f -- "${cur}") )
    fi
    return 0
  fi

  # Offer each sandbox by its last path part when no other sandbox shares it,
  # otherwise by its whole path. Also offer whole paths once the word typed
  # so far has a '/' in it.
  local path
  local paths=()
  local -A count=()
  COMPREPLY=()
  mapfile -t paths < <(sandbox_list)
  for path in "${paths[@]}"; do
    count["${path##*/}"]=$(( ${count["${path##*/}"]:-0} + 1 ))
  done
  for path in "${paths[@]}"; do
    if [ "${count["${path##*/}"]}" -eq 1 ]; then
      opts+=("${path##*/}")
      [[ "${cur}" == */* && "${path}" == */* ]] && opts+=("${path}")
    else
      opts+=("${path}")
      # Typing the start of a shared name lists every sandbox that has it.
      [[ -n "${cur}" && "${path##*/}" == "${cur}"* && "${cur}" != */* ]] && \
        COMPREPLY+=("$(printf '%q' "${path}")")
    fi
  done

  # Matches on the shared names come first: with them, bash only lists.
  if [ ${#COMPREPLY[@]} -gt 0 ]; then
    return 0
  fi

  COMPREPLY=()
  for name in "${opts[@]}"; do
    [[ "${name}" == "${cur}"* ]] && COMPREPLY+=("$(printf '%q' "${name}")")
  done
  return 0
}

# Setup command line completion for g
complete -F _g g

#
# Wrapper for starting Claude Code sessions: update first, then start. Inside
# a sandbox, name the session after the sandbox and turn on Remote Control
# under that name.
#
# A plain 'claude -c' also says "Back", so the continued session gets a turn
# right away instead of waiting for input.
#
# Subcommands ('claude mcp ...', 'claude update', ...) and non-interactive
# runs (--print, --help, --version) go to claude unchanged.
#
function claude {
  local arg
  local remote=()

  case "${1}" in
    agents|attach|auth|auto-mode|doctor|gateway|import|install|logs|mcp|\
    plugin|plugins|purge|respawn|rm|setup-token|stop|kill|ultrareview|\
    update|upgrade)
      command claude "$@"
      return
      ;;
  esac

  for arg in "$@"; do
    case "${arg}" in
      -p|--print|-h|--help|-v|--version)
        command claude "$@"
        return
        ;;
    esac
  done

  command claude update || return

  # Only when nothing else was given: a prompt may already be there.
  if [[ $# -eq 1 && ( "${1}" = -c || "${1}" = --continue ) ]]; then
    set -- "${1}" "Back"
  fi

  if [ -z "${SANDBOX}" ]; then
    command claude "$@"
    return
  fi

  # Leave Remote Control alone if it was asked for explicitly.
  remote=(--remote-control "${SANDBOX}")
  for arg in "$@"; do
    case "${arg}" in
      --remote-control|--remote-control=*) remote=() ;;
    esac
  done

  CLAUDE_SESSION_TITLE="${SANDBOX}" command claude "${remote[@]}" "$@"
}

#
# Setup done once, in the nested shell started by 'g'.
#
if [[ -n "${SANDBOX}" && -z "${SANDBOX_DIR}" ]]; then

  _sandbox_path="$(sandbox_resolve "${SANDBOX}")"
  if [ -z "${_sandbox_path}" ]; then
    echo "Sandbox '${SANDBOX}' doesn't exist in ${SANDBOXES_ROOT}."
    _sandbox_path="${SANDBOX}"
  fi

  # SANDBOX_DIR is the root dir of the sandbox.
  # SANDBOX_DEFAULT is the default directory to jump to in sandbox.
  export SANDBOX_DIR="${SANDBOXES_ROOT}/${_sandbox_path}"
  unset _sandbox_path
  export SANDBOX_DEFAULT="${SANDBOX_DIR}"

  export PS1="($SANDBOX)\$"

  # Start in the sandbox root, so .sandbox can use relative paths.
  cd "${SANDBOX_DIR}"

  if type "sandbox_enter" >& /dev/null; then
    sandbox_enter
  fi

  if [ -e "${SANDBOX_DIR}/.sandbox" ]; then
    . "${SANDBOX_DIR}/.sandbox"
    # If .sandbox changes SANDBOX_DEFAULT, make sure its absolute.
    export SANDBOX_DEFAULT="$(_joinrel "${SANDBOX_DIR}" "${SANDBOX_DEFAULT}")"
  elif [ -e "${SANDBOX_DIR}/venv/bin/activate" ]; then
    # Enter a python virtual environment, if it exists.
    source "${SANDBOX_DIR}/venv/bin/activate"
  fi

  # Keep bash history per sandbox.
  HISTFILE="${SANDBOX_DIR}/.bash_history"

  # Start in the default directory.
  cd "${SANDBOX_DEFAULT}"
fi

#
# Inside a sandbox (including shells nested inside one), 'g' only changes
# directories.
#
if [ -n "${SANDBOX_DIR}" ]; then

  function g {
    if [ -n "${1}" ]; then
      echo 'Exit current sandbox before entering a new one.'
      return 1
    fi

    # Toggle between default directory, and root directory of sandbox.
    if [ "${PWD}" = "${SANDBOX_DEFAULT}" ]; then
      cd "${SANDBOX_DIR}"
    else
      cd "${SANDBOX_DEFAULT}"
    fi
  }

  # Each sandbox has one tmux session, named after it. 'tmux', 'tmux attach'
  # and 'tmux new' (with no other arguments) attach to that session, creating
  # it first if needed. Anything else is passed to tmux unchanged.
  function tmux {
    # Inside tmux already, there is nothing to attach to: act as plain tmux.
    if [ -n "${TMUX}" ]; then
      command tmux "$@"
      return
    fi

    if [ $# -gt 1 ]; then
      command tmux "$@"
      return
    fi

    case "${1}" in
      ''|a|at|att|atta|attac|attach|attach-session|new|new-session)
        # The tmux server may have been started from another sandbox (or
        # none), so say which sandbox this session is for. The empty
        # SANDBOX_DIR makes each shell in the session set itself up.
        command tmux new-session -A -s "${SANDBOX}" -c "${SANDBOX_DIR}" \
          -e "SANDBOX=${SANDBOX}" -e "SANDBOX_DIR="
        ;;
      *)
        command tmux "$@"
        ;;
    esac
  }
fi
