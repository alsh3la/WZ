#!/usr/bin/env python3
"""
Swift Git Push - One Click Solution
Automatically adds, commits, and pushes Swift files to GitHub
"""

import os
import re
import subprocess
import sys
import getpass

# Colors for terminal output
class Colors:
    GREEN = '\033[92m'
    YELLOW = '\033[93m'
    RED = '\033[91m'
    BLUE = '\033[94m'
    RESET = '\033[0m'
    BOLD = '\033[1m'

def print_header(text):
    print(f"\n{Colors.BLUE}{Colors.BOLD}{'='*50}{Colors.RESET}")
    print(f"{Colors.BLUE}{Colors.BOLD}  {text}{Colors.RESET}")
    print(f"{Colors.BLUE}{Colors.BOLD}{'='*50}{Colors.RESET}\n")

def print_success(text):
    print(f"{Colors.GREEN}✅ {text}{Colors.RESET}")

def print_error(text):
    print(f"{Colors.RED}❌ {text}{Colors.RESET}")

def print_info(text):
    print(f"{Colors.YELLOW}ℹ️  {text}{Colors.RESET}")

def print_warning(text):
    print(f"{Colors.YELLOW}⚠️  {text}{Colors.RESET}")

def run_command(cmd, capture_output=True):
    """Run a shell command and return the result."""
    try:
        result = subprocess.run(
            cmd,
            shell=True,
            capture_output=capture_output,
            text=True,
            timeout=120 # 2 minute timeout to prevent hanging
        )
        return result.returncode == 0, result.stdout.strip(), result.stderr.strip()
    except subprocess.TimeoutExpired:
        return False, "", "Command timed out"
    except Exception as e:
        return False, "", str(e)

def find_swift_files(directory="."):
    """Find all Swift files in the project."""
    swift_files = []
    for root, dirs, files in os.walk(directory):
        # Skip hidden directories and common ignore folders
        dirs[:] = [d for d in dirs if not d.startswith('.') and d not in ['build', 'DerivedData', 'Pods']]
        for file in files:
            if file.endswith('.swift'):
                swift_files.append(os.path.join(root, file))
    return swift_files

def check_git_repo():
    success, _, _ = run_command("git rev-parse --git-dir")
    return success

def get_git_status():
    success, output, _ = run_command("git status --porcelain")
    return output if success else ""

def get_current_branch():
    """Returns the current branch name, or "" if in a detached HEAD state
    (git branch --show-current succeeds but prints nothing there — the
    previous `output if success else "main"` fallback never caught that,
    so a push was attempted with an empty branch name)."""
    success, output, _ = run_command("git branch --show-current")
    return output if success and output else ""

def resolve_detached_head():
    """Not on any branch (e.g. after checking out a commit/tag directly).
    There's nothing safe to auto-guess here, so create a branch to hold
    the current commit."""
    print_warning("You're in a 'detached HEAD' state — not currently on any branch.")
    print_info("(This usually happens after checking out a specific commit or tag.)")
    branch = input("Name for a new branch to hold this work [main]: ").strip() or "main"

    success, _, error = run_command(f"git checkout -b {branch}")
    if success:
        print_success(f"Created and switched to branch '{branch}'")
        return branch

    if "already exists" in error.lower():
        # Branch exists but isn't checked out — just switch to it.
        success, _, error = run_command(f"git checkout {branch}")
        if success:
            print_success(f"Switched to existing branch '{branch}'")
            return branch

    print_error(f"Couldn't create/switch to branch '{branch}': {error}")
    return ""

def get_remote_url():
    success, output, _ = run_command("git remote get-url origin")
    return output if success else ""

def set_https_remote(username, repo_name):
    https_url = f"https://github.com/{username}/{repo_name}.git"
    success, _, _ = run_command(f"git remote set-url origin {https_url}")
    return success

def extract_repo_info(remote_url):
    # Strip trailing slashes/whitespace so a URL like ".../WZ.git/" still
    # parses to repo_name "WZ" instead of "".
    remote_url = remote_url.strip().rstrip("/")
    if remote_url.startswith("git@github.com:"):
        parts = remote_url.replace("git@github.com:", "").replace(".git", "").split("/")
        return parts[0], parts[1] if len(parts) > 1 else ""
    elif "github.com" in remote_url:
        parts = remote_url.split("github.com/")[-1].replace(".git", "").split("/")
        return parts[0], parts[1] if len(parts) > 1 else ""
    return "", ""

def is_valid_github_username(username):
    """GitHub usernames: alphanumeric + hyphens, no leading/trailing hyphen,
    max 39 chars. Rejects things like an email address slipping in as the
    username (the actual cause of 'Repository not found' errors like
    .../alsh3la@dr.com/WZ.git)."""
    if not username or "@" in username:
        return False
    return bool(re.match(r'^[A-Za-z0-9](?:[A-Za-z0-9-]{0,37}[A-Za-z0-9])?$', username))

def reset_remote(current_username="", current_repo=""):
    """Interactively fix the 'origin' remote — used both proactively (a
    malformed URL is detected before pushing) and reactively (GitHub
    replied 'Repository not found')."""
    print_warning("Resetting the 'origin' remote...")

    while True:
        prompt = f"GitHub username{f' [{current_username}]' if current_username else ''}: "
        entered = input(prompt).strip()
        username = entered or current_username
        if "@" in username:
            print_error("That looks like an email address, not your GitHub username.")
            continue
        if not is_valid_github_username(username):
            print_error("Not a valid GitHub username (letters, numbers, hyphens only).")
            continue
        break

    repo_prompt = f"Repository name{f' [{current_repo}]' if current_repo else ''}: "
    repo_name = (input(repo_prompt).strip() or current_repo).rstrip("/")
    if repo_name.endswith(".git"):
        repo_name = repo_name[:-4]

    https_url = f"https://github.com/{username}/{repo_name}.git"

    has_origin, _, _ = run_command("git remote get-url origin")
    if has_origin:
        run_command(f"git remote set-url origin {https_url}")
    else:
        run_command(f"git remote add origin {https_url}")

    print_success(f"Remote 'origin' set to: {https_url}")
    return username, repo_name

def ensure_gitignore():
    """Ensure .gitignore exists and contains Pods/ exclusion."""
    gitignore_path = os.path.join(os.getcwd(), ".gitignore")
    if not os.path.exists(gitignore_path):
        with open(gitignore_path, 'w') as f:
            f.write("# Xcode\nbuild/\nDerivedData/\n\n# CocoaPods (1GB+)\nPods/\n")
        print_success("Created .gitignore with Pods exclusion")
        return True
    else:
        with open(gitignore_path, 'r') as f:
            if "Pods/" not in f.read():
                with open(gitignore_path, 'a') as f:
                    f.write("\n# CocoaPods (1GB+)\nPods/\n")
                print_success("Added Pods/ to .gitignore")
        return False

def untrack_pods_if_needed():
    """Remove Pods from current git tracking if someone accidentally staged it."""
    success, output, _ = run_command("git ls-files Pods/")
    if success and output:
        print_info("Removing accidentally tracked Pods from staging...")
        run_command("git rm -r --cached Pods/")
        return True
    return False

def get_conflicted_files():
    success, output, _ = run_command("git diff --name-only --diff-filter=U")
    if not success or not output:
        return []
    return [line for line in output.splitlines() if line.strip()]

def handle_merge_conflict(branch):
    """A `git pull --rebase` hit a real conflict. Aborts the in-progress
    rebase (leaves the working tree clean either way) and then asks how to
    proceed, since there's no safe fully-automatic resolution.

    Returns (success, outcome) where outcome is one of:
      "manual"          — user will resolve by hand, nothing was pushed
      "force_pushed"     — local version was force-pushed over the remote
      "reset_to_remote"  — local branch was hard-reset to match the remote
      "cancelled"        — user backed out
    """
    conflicted = get_conflicted_files()

    print_error("Merge conflict — git can't auto-combine your local and remote changes.")
    if conflicted:
        print_info("Conflicting files:")
        for f in conflicted:
            print(f"   • {f}")

    # Leave the working tree clean before doing anything else.
    run_command("git rebase --abort")

    print()
    print_info("How do you want to resolve this?")
    print("  [1] Stop here — I'll resolve the conflicts by hand")
    print("  [2] Force-push MY local version (overwrites the remote copy)")
    print("  [3] Discard my local commit(s) and reset to the remote version")
    choice = input("Choice [1]: ").strip() or "1"

    if choice == "2":
        print_warning("This will overwrite whatever is on GitHub with your local branch.")
        confirm = input("Type 'yes' to confirm: ").strip().lower()
        if confirm != "yes":
            print_info("Cancelled.")
            return False, "cancelled"
        print_info("Force-pushing (with lease, so it still fails safely if the remote moved again)...")
        success, output, error = run_command(f"git push --force-with-lease origin {branch}")
        if success or "Everything up-to-date" in f"{output}\n{error}":
            print_success("Force-pushed local changes to remote.")
            return True, "force_pushed"
        print_error(f"Force push failed: {error}")
        return False, "error"

    if choice == "3":
        print_warning("This will discard any local commits not on the remote.")
        confirm = input("Type 'yes' to confirm: ").strip().lower()
        if confirm != "yes":
            print_info("Cancelled.")
            return False, "cancelled"
        run_command(f"git fetch origin {branch}")
        success, _, error = run_command(f"git reset --hard origin/{branch}")
        if success:
            print_success("Local branch reset to match remote.")
            return True, "reset_to_remote"
        print_error(f"Reset failed: {error}")
        return False, "error"

    print_warning("Rebase aborted, working tree is clean. Resolve the conflicts manually, then rerun this script:")
    print_info("  git pull --rebase origin " + branch)
    print_info("  # fix conflicts, then: git add <files> && git rebase --continue")
    return False, "manual"

def pull_with_rebase(branch):
    print_info(f"Pulling remote changes for branch '{branch}'...")
    success, output, error = run_command(f"git pull --rebase origin {branch}")
    
    if success:
        print_success("Successfully pulled and rebased remote changes")
        return True, "success"
    elif "CONFLICT" in error or "CONFLICT" in output:
        print_warning("Merge conflicts detected! Resolve them manually.")
        return False, "conflict"
    elif "no tracking information" in error:
        return True, "no_upstream"
    else:
        print_error(f"Pull failed: {error}")
        return False, "error"

def smart_push(branch, username, repo_name, allow_reset_retry=True):
    """Returns (success, message_or_error, username, repo_name) — username/
    repo_name are returned back out since a reset can change them."""
    print_info(f"Pushing to branch: {branch}")
    
    success, output, error = run_command(f"git push origin {branch}")
    
    if success:
        return True, "success", username, repo_name
    
    combined = f"{output}\n{error}"

    # Handle successful no-op pushes
    if "Everything up-to-date" in combined:
        print_success("Already up to date!")
        return True, "up_to_date", username, repo_name

    # Repository doesn't exist / remote URL is malformed — the case this
    # was added for (e.g. an email address ending up as the "username").
    if "repository not found" in combined.lower() or "not found" in combined.lower():
        print_error("GitHub says this repository doesn't exist (or the remote URL is malformed).")
        print_info(f"Current remote: {get_remote_url()}")

        if not allow_reset_retry:
            return False, error, username, repo_name

        choice = input("Reset the 'origin' remote and try again? [Y/n]: ").strip().lower()
        if choice not in ("", "y", "yes"):
            return False, error, username, repo_name

        username, repo_name = reset_remote(username, repo_name)
        print_info("Retrying push...")
        # After a reset there may be no upstream tracking yet, so fall
        # through to the same "no tracking information" handling below
        # rather than duplicating the retry logic.
        return smart_push(branch, username, repo_name, allow_reset_retry=False)

    # Handle remote rejections
    if "rejected" in error.lower() or "fetch first" in error.lower():
        print_warning("Remote has changes that you don't have locally")
        pull_success, result = pull_with_rebase(branch)
        
        if pull_success:
            print_info("Retrying push...")
            success, output, error = run_command(f"git push origin {branch}")
            if success or "Everything up-to-date" in f"{output}\n{error}":
                return True, "success", username, repo_name
            return False, error, username, repo_name

        if result == "conflict":
            resolved, outcome = handle_merge_conflict(branch)
            if not resolved:
                return False, outcome, username, repo_name
            if outcome == "force_pushed":
                return True, "success", username, repo_name
            # reset_to_remote: local now matches remote, so there may be
            # nothing left to push — try anyway in case of no-op.
            success, output, error = run_command(f"git push origin {branch}")
            if success or "Everything up-to-date" in f"{output}\n{error}":
                return True, "success", username, repo_name
            return False, error, username, repo_name

        return False, result, username, repo_name
    
    elif "no tracking information" in error.lower():
        print_info("Setting upstream branch...")
        success, output, error = run_command(f"git push -u origin {branch}")
        if success or "Everything up-to-date" in f"{output}\n{error}":
            return True, "success", username, repo_name
        return False, error, username, repo_name
    
    return False, error, username, repo_name

def main():
    print_header("Swift Git Push - One Click Solution")
    
    if len(sys.argv) > 1:
        project_dir = sys.argv[1]
        os.chdir(project_dir)
    else:
        project_dir = os.getcwd()
    print_info(f"Working directory: {project_dir}")
    
    # Step 1: Check Git
    print_header("Step 1: Checking Git Repository")
    if not check_git_repo():
        print_error("Not a git repository!")
        print_info("Initializing git repository...")
        run_command("git init")
        print_success("Git repository initialized")
    else:
        print_success("Git repository found")
    
    # Step 2: Protect against Pods
    print_header("Step 2: Ensuring Pods is Excluded")
    ensure_gitignore()
    untrack_pods_if_needed()
    
    # Step 3: Find Swift files
    print_header("Step 3: Finding Swift Files")
    swift_files = find_swift_files()
    if swift_files:
        print_success(f"Found {len(swift_files)} Swift files")
    else:
        print_error("No Swift files found!")
        return
    
    # Step 4: Commit
    print_header("Step 4: Checking & Committing Changes")
    status = get_git_status()
    
    if status.strip():
        print_info("Staging files...")
        run_command("git add .")
        
        commit_message = input("Commit message (press Enter for default): ").strip()
        if not commit_message:
            commit_message = f"Update Swift files - {len(swift_files)} files"
        
        success, _, error = run_command(f'git commit -m "{commit_message}"')
        if success:
            print_success(f"Committed: {commit_message}")
        elif "nothing to commit" not in error.lower():
            print_error(f"Commit failed: {error}")
            return
    else:
        print_info("No local changes to commit")
    
    # Step 5: Remote
    print_header("Step 5: Checking Remote")
    remote_url = get_remote_url()
    username, repo_name = "", ""

    if not remote_url:
        print_error("No remote configured!")
        username, repo_name = reset_remote()
    else:
        print_info(f"Remote: {remote_url}")
        username, repo_name = extract_repo_info(remote_url)
        
        if remote_url.startswith("git@"):
            print_info("Switching to HTTPS...")
            set_https_remote(username, repo_name)

        # Proactively catch a malformed remote (e.g. an email address
        # instead of a username) before even attempting the push.
        if not is_valid_github_username(username) or not repo_name:
            print_error(f"Remote URL looks malformed (parsed username: '{username}').")
            username, repo_name = reset_remote(username, repo_name)
    
    # Step 6: Credentials
    print_header("Step 6: GitHub Credentials")
    if not username:
        username = input("GitHub username: ").strip()
    
    success, _, _ = run_command(f"git credential-osxkeychain get <<EOF\nprotocol=https\nhost=github.com\n\nEOF")
    if not success:
        print_info("Enter your Personal Access Token:")
        token = getpass.getpass("Token (hidden): ").strip()
        cred_cmd = f'git credential-osxkeychain store <<EOF\nprotocol=https\nhost=github.com\nusername={username}\npassword={token}\n\nEOF'
        run_command(cred_cmd)
        print_success("Credentials saved")
    
    # Step 7: Push
    print_header("Step 7: Pushing to GitHub")
    branch = get_current_branch()

    if not branch:
        branch = resolve_detached_head()
        if not branch:
            print_error("Can't push without a branch. Aborting.")
            print_header("Done! 🎉")
            return

    success, error, username, repo_name = smart_push(branch, username, repo_name)
    
    if success:
        print_success(f"Successfully pushed to GitHub!")
        print_info(f"View your code at: https://github.com/{username}/{repo_name}")
    else:
        print_error(f"Push failed: {error}")
    
    print_header("Done! 🎉")

if __name__ == "__main__":
    try:
        main()
    except KeyboardInterrupt:
        print(f"\n{Colors.YELLOW}Cancelled by user{Colors.RESET}")
    except Exception as e:
        print_error(f"Error: {e}")