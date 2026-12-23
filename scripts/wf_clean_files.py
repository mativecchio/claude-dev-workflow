"""The files git ignores in a worktree, which it deletes without a word. For /wf-clean.
Only names leave this module, never contents: a .env is one of them."""
import filecmp
import os
import stat


def _listed(repo, path, *args):
    return [e for e in repo.git("-C", path, "ls-files", "-z", "-o", *args, timeout=30).split("\0") if e]


def same_file(a, b):
    """Same type and same bytes, or same link target. What cannot be read is different."""
    try:
        sa, sb = os.lstat(a), os.lstat(b)
        if stat.S_IFMT(sa.st_mode) != stat.S_IFMT(sb.st_mode):
            return False
        if stat.S_ISLNK(sa.st_mode):
            return os.readlink(a) == os.readlink(b)
        return stat.S_ISREG(sa.st_mode) and filecmp.cmp(a, b, shallow=False)
    except OSError:
        return False


def at_risk(repo, path, copied, envs):
    """[path, size, mtime] of the untracked files under the worktree.copy paths, and of the .env
    files found, that are not the same in the main checkout, or are missing there."""
    found = list(envs)
    for entry in copied:
        # A path that is not in this worktree lists nothing, which is right: nothing to lose.
        found += [f for f in _listed(repo, path, "--", entry) if not f.endswith("/")]
    return [repo.stamp(path, f) for f in sorted(set(found))
            if not same_file(os.path.join(path, f), os.path.join(repo.root, f))]


def ignored(repo, path):
    """Top-level names of everything git ignores there; a folder ends in "/"."""
    return sorted(_listed(repo, path, "-i", "--exclude-standard", "--directory"))


def _is_env(name):  # .env.local, .envrc, .env-production...
    return name.startswith(".env")


def inside(path, names, known):
    """(repositories, .env files) among what git ignores, which go with the worktree and which its
    status does not show. known: real paths of the registered worktrees, told apart elsewhere."""
    found, envs = [], [n for n in names if not n.endswith("/") and _is_env(os.path.basename(n))]
    for name in (n for n in names if n.endswith("/") and os.path.basename(n[:-1]) != "node_modules"):
        for here, folders, files in os.walk(os.path.join(path, name)):
            if ".git" in folders or ".git" in files:
                if os.path.realpath(here) not in known:
                    found.append(os.path.relpath(here, path))
                folders[:] = []
                continue
            envs += [os.path.relpath(os.path.join(here, f), path) for f in files if _is_env(f)]
            folders[:] = [d for d in folders if d != "node_modules"]
    return sorted(found), envs
