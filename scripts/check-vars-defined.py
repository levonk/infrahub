#!/usr/bin/env python3
"""Static lint: every variable referenced in playbooks/roles/templates must be
defined in the vault, group_vars, host_vars, inventory vars, role defaults,
play-level vars, register:, or set_fact:.

Catches the silent-empty class of bug: a var referenced with |default()
that was never defined anywhere resolves to empty with zero complaints.

Usage: scripts/check-vars-defined.py [--strict]
  default: report only, exit 0 (advisory)
  --strict: exit 1 if any undefined references found
"""
import os, re, subprocess, sys, yaml

REPO = subprocess.run(["git","-C",os.path.dirname(os.path.abspath(__file__)),"rev-parse","--show-toplevel"],
                      capture_output=True,text=True).stdout.strip()
ANSIBLE_ROOTS = ["shared/active/02-config/ansible", "levonk/active/02-config/ansible"]

# Ansible magic variables & loop scaffolding that are always "defined"
MAGIC = {
    "item","hostvars","groups","group_names","inventory_hostname","inventory_hostname_short",
    "play_hosts","ansible_play_hosts","role_name","role_path","playbook_dir","inventory_dir",
    "inventory_file","ansible_version","ansible_check_mode","ansible_diff_mode","ansible_facts",
    "ansible_host","ansible_user","ansible_port","ansible_connection","ansible_become",
    "omit","ansible_loop","loop","ansible_run_tags","ansible_skip_tags","ansible_verbosity",
    "ansible_inventory_sources","ansible_limit","ansible_parent_role_names","ansible_parent_role_paths",
    "ansible_role_names","ansible_dependent_role_names","ansible_search_path","environment","vars",
    "lookup","now","pipe","query","random","range","true","false","True","False","none","None","null",
}
FACT_RE = re.compile(r"^ansible_")
LOOPVAR_RE = re.compile(r"^item\d*$")

def load_yaml_keys(path):
    try:
        with open(path) as f:
            data = yaml.safe_load(f)
        if isinstance(data, dict):
            return set(data.keys())
    except Exception:
        pass
    return set()

def collect_yaml_files(root):
    for dp, dn, fn in os.walk(root):
        dn[:] = [d for d in dn if d not in (".git","node_modules")]
        for f in fn:
            if f.endswith((".yml",".yaml")):
                yield os.path.join(dp,f)

def main():
    defined = set()
    defined_src = {}  # name -> defining file (first wins)
    def mark_defined(names, src):
        for n in names:
            defined.add(n)
            defined_src.setdefault(n, src)
    files_by_root = {}
    for rel in ANSIBLE_ROOTS:
        root = os.path.join(REPO, rel)
        if not os.path.isdir(root):
            continue
        files_by_root[rel] = sorted(collect_yaml_files(root))

    # 1. definitions from group_vars / host_vars / inventories
    for rel, files in files_by_root.items():
        for f in files:
            parts = f.split(os.sep)
            if any(seg in parts for seg in ("group_vars","host_vars","inventories","infrastructure")):
                mark_defined(load_yaml_keys(f), os.path.relpath(f, REPO))
            # role defaults + role vars
            if re.search(r"roles/[^/]+/(defaults|vars)/", f):
                mark_defined(load_yaml_keys(f), os.path.relpath(f, REPO))

    # 1b. vault keys
    vault_keys = subprocess.run(
        [os.path.join(REPO,"scripts/view-vault.sh"),"--keys"],
        capture_output=True,text=True)
    if vault_keys.returncode == 0:
        for line in vault_keys.stdout.splitlines():
            line=line.strip()
            if re.match(r"^[A-Za-z_][A-Za-z0-9_]*$", line):
                defined.add(line)
                defined_src.setdefault(line, "levonk vault")
    else:
        print("WARN: view-vault.sh failed — vault keys unknown, results partial", file=sys.stderr)

    # 2. register / set_fact / play-vars definitions + collect usage
    reg_re = re.compile(r"^\s*register:\s*([A-Za-z_][A-Za-z0-9_]*)", re.M)
    setfact_re = re.compile(r"^\s*(?:[A-Za-z0-9_.]+\.)?set_fact:\s*\n((?:\s+[A-Za-z_][A-Za-z0-9_]*:.*\n)+)", re.M)
    setfact_inline_re = re.compile(r"^\s*([A-Za-z_][A-Za-z0-9_]*)\s*=", re.M)
    varref_re = re.compile(r"\{\{(.*?)\}\}", re.S)

    uses = {}  # name -> list of files
    template_files = []
    for rel in ANSIBLE_ROOTS:
        root = os.path.join(REPO, rel)
        if not os.path.isdir(root): continue
        for dp, dn, fn in os.walk(root):
            dn[:] = [d for d in dn if d != ".git"]
            for f in fn:
                if f.endswith((".j2",)):
                    template_files.append(os.path.join(dp,f))

    all_files = [f for files in files_by_root.values() for f in files] + template_files
    for path in all_files:
        try:
            text = open(path, errors="replace").read()
        except Exception:
            continue
        defined |= set(reg_re.findall(text))
        for block in setfact_re.findall(text):
            defined |= set(re.findall(r"^\s+([A-Za-z_][A-Za-z0-9_]*):", block, re.M))
        # play-level vars blocks (approximate: any 'vars:' block keys in playbooks)
        for m in re.finditer(r"^\s*vars:\s*\n((?:\s+[A-Za-z_][A-Za-z0-9_]*:.*\n?)+)", text, re.M):
            defined |= set(re.findall(r"^\s+([A-Za-z_][A-Za-z0-9_]*):", m.group(1), re.M))
        for lvm in re.finditer(r"loop_var:\s*([A-Za-z_][A-Za-z0-9_]*)", text):
            defined.add(lvm.group(1))
        for lm in re.finditer(r"\{%[-+]?\s*for\s+([A-Za-z_][A-Za-z0-9_]*)(?:\s*,\s*([A-Za-z_][A-Za-z0-9_]*))?\s+in", text):
            defined.add(lm.group(1))
            if lm.group(2): defined.add(lm.group(2))
        for sm in re.finditer(r"\{%[-+]?\s*set\s+([A-Za-z_][A-Za-z0-9_]*)", text):
            defined.add(sm.group(1))
        for wm in re.finditer(r"^\s*-?\s*(?:when|until|failed_when|changed_when|that):\s*(.+)$|^\s+-\s+([A-Za-z_][A-Za-z0-9_ .|()'\"!=<>]+(?:is defined|is not defined|is truthy|\|.*)?)$", text, re.M):
            clause = wm.group(1) or wm.group(2) or ""
            if "{{" in clause:
                continue  # templated clauses handled by varref pass
            for tok in re.findall(r"\b([A-Za-z_][A-Za-z0-9_]*)\b", clause):
                if tok in ("is","defined","not","and","or","in","true","false","none","True","False","None","truthy","falsy","undefined","eq","ne","lt","gt","le","ge","iterable","string","number","mapping","sequence","sameas","version","divisibleby","even","odd","search","match","regex","success","failed","changed","skipped","reachable"):
                    continue
                uses.setdefault(tok, {"files": set(), "worst": "optional"})
                uses[tok]["files"].add(os.path.relpath(path, REPO) + " (when-clause)")
        JINJA_WORDS = {"default","join","length","string","int","float","bool","list","dict","lower","upper",
            "b64encode","b64decode","to_json","to_yaml","from_json","from_yaml","quote","squote","trim","regex_replace",
            "replace","split","first","last","sort","unique","flatten","map","select","reject","selectattr","rejectattr",
            "groupby","sum","min","max","round","format","indent","wordwrap","capitalize","title","urlencode","basename",
            "dirname","expanduser","realpath","relpath","splitext","win_basename","win_dirname","win_splitdrive",
            "is","defined","undefined","not","and","or","in","true","false","none","True","False","None","if","else","endif",
            "truthy","falsy","eq","ne","lt","gt","le","ge","equalto","iterable","number","mapping","sequence","sameas",
            "version","divisibleby","even","odd","search","match","test","filter","abs","attr","batch","center","count",
            "d","e","escape","filesizeformat","forceescape","hash","items","keys","values","pprint","random","reverse",
            "safe","slice","sortby","striptags","to_nice_json","to_nice_yaml","mandatory","combine","dict2items","items2dict",
            "extract","product","permutations","zip","zip_longest","subelements","lookup","query","vars","namespace"}
        for m in varref_re.finditer(text):
            expr = m.group(1)
            ids = re.findall(r"(?<![.'\"\w])([A-Za-z_][A-Za-z0-9_]*)", expr)
            if not ids:
                continue
            name = ids[0]
            if "default" in expr:
                if re.search(r"default\s*\(\s*(''|\"\"|\[\]|\{\})\s*\)", expr):
                    cls = "empty-default"   # the silent-empty bug class (tailscale auth key)
                else:
                    cls = "optional"        # real fallback — intentional override hook
            else:
                cls = "hard"                # bare ref — ansible runtime-errors if truly undefined
            order = {"hard": 0, "empty-default": 1, "optional": 2}
            rel = os.path.relpath(path, REPO)
            for i, tok in enumerate(ids):
                if tok in JINJA_WORDS:
                    continue
                uses.setdefault(tok, {"files": set(), "worst": "optional"})
                u = uses[tok]
                u["files"].add(rel)
                tokcls = cls if i == 0 else "optional"  # classification belongs to the subject only
                if order[tokcls] < order[u["worst"]]:
                    u["worst"] = tokcls

    # also: vars referenced in when:/failed_when:/until etc are hard to extract
    # reliably without full ansible parsing — template refs cover most usage.

    buckets = {"hard": {}, "empty-default": {}, "optional": {}}
    for name, u in sorted(uses.items()):
        if name in defined or name in MAGIC or FACT_RE.match(name) or LOOPVAR_RE.match(name):
            continue
        buckets[u["worst"]][name] = sorted(u["files"])

    rc = 0
    for cls, label, desc in [
        ("hard", "BARE REFERENCES (runtime error or dead code if truly undefined)",
         "referenced with no default filter and defined nowhere"),
        ("empty-default", "EMPTY-DEFAULT REFERENCES (the silent-noop bug class)",
         "default('')/[]/{} means a missing key silently disables the feature"),
    ]:
        items = buckets[cls]
        if not items:
            continue
        print(f"{label} — {len(items)} vars {desc}:\n")
        for name, files in items.items():
            locs = files if len(files) <= 2 else files[:2] + [f"...+{len(files)-2} more"]
            print(f"  {name}")
            for loc in locs[:3]:
                print(f"    {loc}")
        print()
        rc = 1
    # reverse: defined in var-files/vault but never referenced anywhere
    local_only = set(defined) - set(defined_src)  # register/set_fact/loop — skip
    unused = {}
    for name, src in sorted(defined_src.items()):
        if name in uses or name in MAGIC or FACT_RE.match(name):
            continue
        unused.setdefault(src, []).append(name)
    total_unused = sum(len(v) for v in unused.values())
    print(f"DEFINED BUT NEVER REFERENCED — {total_unused} vars (dead config or broken wiring):\n")
    for src, names in sorted(unused.items(), key=lambda kv: -len(kv[1])):
        print(f"  {src} ({len(names)}):")
        show = names if len(names) <= 8 else names[:8] + [f"...+{len(names)-8} more"]
        for n in show:
            print(f"    {n}")
    print()

    opt = buckets["optional"]
    print(f"(plus {len(opt)} optional-override hooks with real fallbacks — intentional, not reported)")
    print("(note: some hits may be false positives — role-call params, vars defined in")
    print(" inventory group vars nested structure, or include-passed vars the linter can't see)")
    return rc if "--strict" in sys.argv else 0

sys.exit(main())
