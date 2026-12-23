"""The files git ignores in a worktree, which it deletes without a word. For /wf-clean.
Only names leave this module, never contents: a .env is one of them."""
import filecmp
import os
import shutil
import stat
import tempfile
import time


def _listed(repo, path, *args):
    return [e for e in repo.at(path, "ls-files", "-z", "-o", *args, timeout=30).split("\0") if e]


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


def _within(folder, path):
    """Whether path is folder or inside it, as written or once its links are followed."""
    real = os.path.realpath(folder)
    return any(os.path.commonpath([f, p]) == f for f in {os.path.normpath(folder), real} for p in (os.path.normpath(path), os.path.realpath(path)))


def _links_to(a, b, folder):
    """Whether a is just a link to b, which is not in folder: nothing is lost with a."""
    try:
        return os.path.islink(a) and os.path.samefile(a, b) and not _within(folder, os.path.realpath(b))
    except OSError:
        return False


def _in_repo(root, entry):
    """A worktree.copy entry as a path inside the repo, also one written through a link to it; ""
    when it is outside, where a worktree holds nothing of it."""
    if not entry:
        return ""
    full = os.path.join(root, entry)
    real = os.path.join(os.path.realpath(os.path.dirname(full.rstrip("/"))), os.path.basename(full.rstrip("/")))
    for path, base in ((full, root), (real, os.path.realpath(root)), (os.path.realpath(full), os.path.realpath(root))):
        inside = os.path.relpath(path, base)
        if inside.split(os.sep)[0] != "..":
            return inside
    return ""


def at_risk(repo, path, copied, envs):
    """[path, size, mtime] of the untracked files under the worktree.copy paths, and of the .env
    files found, that are not the same in the main checkout, or are missing there."""
    found = list(envs)
    for entry in copied:
        entry = _in_repo(repo.root, entry)
        if not entry:
            continue
        # A path that is not in this worktree lists nothing, which is right: nothing to lose.
        found += [f for f in _listed(repo, path, "--", entry) if not f.endswith("/")]
    return [repo.stamp(path, f) for f in sorted(set(found))
            if not same_file(os.path.join(path, f), os.path.join(repo.root, f))
            and not _links_to(os.path.join(path, f), os.path.join(repo.root, f), path)]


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


class Refused(Exception):
    pass


class Exists(Exception):
    """The main checkout has another version: replacing it needs its own yes."""


def keep(repo, path, name, replace=False):
    """Copies one ignored file of a worktree to the main checkout. Returns where the replaced one was
    saved, or "". The caller checked that git lists it there as at risk."""
    source, target = os.path.join(path, name), os.path.join(repo.root, name)
    root, folder = os.path.realpath(repo.root), os.path.realpath(os.path.dirname(target))
    if os.path.commonpath([root, folder]) != root:
        raise Refused("its folder in the main checkout leads outside of it")
    if repo.git("ls-files", "-z", "--", ":(literal)" + name):
        raise Refused("the main checkout has it committed")
    mode = os.lstat(source).st_mode
    if not (stat.S_ISREG(mode) or stat.S_ISLNK(mode)):
        raise Refused("it is not a file")
    if stat.S_ISLNK(mode):
        leads = os.readlink(source)
        if not os.path.isabs(leads) or _within(path, leads):
            raise Refused("it is a link that only leads somewhere from that worktree")
    if os.path.lexists(target) and not stat.S_ISREG(os.lstat(target).st_mode) and not os.path.islink(target):
        raise Refused("in the main checkout it is not a file")
    os.makedirs(folder, exist_ok=True)
    saved, holding = "", tempfile.mkdtemp(prefix=".env.wf-clean-", dir=folder)
    try:
        copy = os.path.join(holding, "copy")
        shutil.copy2(source, copy, follow_symlinks=False)
        if os.path.lexists(target):
            if not replace:
                raise Exists(name)
            saved = _backup(repo, target, name)
            os.replace(copy, target)
        else:
            _place(copy, target, name)
    finally:
        shutil.rmtree(holding, ignore_errors=True)
    return saved


def _place(copy, target, name):
    """Puts it there only if nothing is: another session may have just written it."""
    try:
        if os.path.islink(copy):
            os.symlink(os.readlink(copy), target)
        else:
            os.link(copy, target)
    except FileExistsError:
        raise Exists(name)


def _backup(repo, target, name):
    """Inside the git dir, where a secret can never be committed."""
    base = repo.common() / "wf-clean" / "backups"
    base.mkdir(mode=0o700, parents=True, exist_ok=True)
    saved = os.path.join(tempfile.mkdtemp(prefix=time.strftime("%Y%m%d-%H%M%S-"), dir=base), name)
    os.makedirs(os.path.dirname(saved), mode=0o700, exist_ok=True)
    shutil.copy2(target, saved, follow_symlinks=False)
    return saved
