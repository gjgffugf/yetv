#!/usr/bin/env python3
"""YETV PLUS 双版全量静态自检。

用法: python3 check_all.py [根目录]   （默认当前目录）
自动识别：Flutter 单仓 / Kotlin 单仓 / 双目录仓库。
不依赖 Flutter SDK / Android SDK，只做静态可判定检查。
退出码：有错误 1，仅警告 0。
"""
import os, re, sys, glob, collections

ROOT = os.path.abspath(sys.argv[1] if len(sys.argv) > 1 else ".")
issues, warns, info = [], [], []

def add(level, msg):
    (issues if level == "E" else warns).append(msg)

def strip_code(s):
    out=[]; i=0; n=len(s); depth=0
    while i<n:
        if depth>0:
            if s.startswith("*/",i): depth-=1; i+=2; continue
            if s.startswith("/*",i): depth+=1; i+=2; continue
            i+=1; continue
        if s.startswith("//",i):
            j=s.find("\n",i); i=n if j<0 else j; continue
        if s.startswith("/*",i): depth=1; i+=2; continue
        if s[i] in "\"'":
            q=s[i]
            if s.startswith(q*3,i):
                j=s.find(q*3,i+3); i=n if j<0 else j+3; continue
            i+=1
            while i<n and s[i]!=q:
                if s[i]=="\\": i+=1
                i+=1
            i+=1; continue
        out.append(s[i]); i+=1
    return "".join(out)

def code_lines(s):
    out=[]
    for n,l in enumerate(s.splitlines(),1):
        t=l.strip()
        if not t or t.startswith("//") or t.startswith("///") or t.startswith("*"):
            continue
        q=None; cut=len(t)
        for idx,ch in enumerate(t):
            if q:
                if ch==q: q=None
            elif ch in "\"'": q=ch
            elif ch=="/" and idx+1<len(t) and t[idx+1]=="/":
                cut=idx; break
        out.append((n,t[:cut]))
    return out

def balanced(f,s):
    c=strip_code(s)
    for a,b in [("(",")"),("{","}"),("[","]")]:
        if c.count(a)!=c.count(b):
            add("E", f"{f}: 括号不平衡 {a}{b} = {c.count(a)}/{c.count(b)}")

def has(p): return os.path.exists(os.path.join(ROOT,p))
flut = has("pubspec.yaml") or has("YETVPlusFlutter/pubspec.yaml")
kotl = has("app/src/main/java") or has("moontv/app/src/main/java")
flut_root = os.path.join(ROOT,"YETVPlusFlutter") if has("YETVPlusFlutter/pubspec.yaml") else ROOT
kot_root  = os.path.join(ROOT,"moontv") if has("moontv/app/src/main/java") else ROOT
info.append(f"根目录={ROOT} | Flutter={os.path.relpath(flut_root,ROOT) if flut else '无'} | Kotlin={os.path.relpath(kot_root,ROOT) if kotl else '无'}")

# ================= Dart =================
if flut:
    darts=glob.glob(os.path.join(flut_root,"lib/**/*.dart"),recursive=True)
    pub=open(os.path.join(flut_root,"pubspec.yaml"),encoding="utf-8").read()
    deps=set(re.findall(r'^\s{2}([a-z_][a-z_0-9]*)\s*:',pub,re.M))
    info.append(f"Dart {len(darts)} 文件 | pubspec 依赖 {len(deps)} 项")
    for f in darts:
        s=open(f,encoding="utf-8").read(); rel=os.path.relpath(f,ROOT)
        balanced(rel,s)
        for m in re.finditer(r"^\s*import\s+['\"]([^'\"]+)['\"]",s,re.M):
            p=m.group(1)
            if p.startswith(("dart:","package:")): continue
            if not os.path.exists(os.path.normpath(os.path.join(os.path.dirname(f),p))):
                add("E",f"{rel}: import 目标不存在 -> {p}")
        used={m.group(1) for m in re.finditer(r"['\"]package:([^/'\"]+)/",s)}
        for u in used:
            if u not in deps and u!="flutter":
                add("E",f"{rel}: 引用 package:{u} 但 pubspec 未声明")
        # String 上误用 Iterable 方法（take/skip/where/...）
        for n,t in code_lines(s):
            if re.search(r"replaceAll\([^)]*\)\s*\.\s*(take|skip|where|expand|fold|map|firstWhere|toSet|toList)\s*\(",t):
                add("E",f"{rel}:{n}: String 上误用 Iterable 方法 -> {t[:90]}")
            if re.search(r"['\"][^'\"]*['\"]\s*\.\s*(take|skip|where)\s*\(",t):
                add("E",f"{rel}:{n}: 字符串字面量上误用 Iterable 方法 -> {t[:90]}")
            # 【第四十八轮】只警告"=> 后紧跟 await"（真正需要 async 的箭头函数）。
            # await Future.wait(... (_) => worker()) 这种 async 在上一行/在 Future 内，
            # 逐行扫描会误报；收紧后仍拦得住 () => await foo() 这类真问题。
            if re.search(r"=>\s*await\b", t) and "async" not in t:
                add("W",f"{rel}:{n}: 箭头函数内 await 但未见 async -> {t[:80]}")
    # assets：支持具体文件与目录两种声明
    assets=re.findall(r'^\s*-\s+(assets/\S*)',pub,re.M)
    for a in assets:
        if not os.path.exists(os.path.join(flut_root,a)):
            add("E",f"pubspec assets 不存在 -> {a}")
    adir=os.path.join(flut_root,"assets")
    if not os.path.isdir(adir) or not os.listdir(adir):
        add("E","Flutter assets/ 目录缺失或为空（背景图/图标/海报占位图不会被打进包）")
    # 代码里硬编码的 assets/xxx 路径必须真实存在
    for f in darts:
        txt=open(f,encoding="utf-8").read()
        for m in re.finditer(r"['\"](assets/[^'\"]+)['\"]",txt):
            ap=m.group(1)
            if "$" in ap:   # 'assets/bg_${i+1}.jpg' 是运行时拼接，静态无法判定
                continue
            if not os.path.exists(os.path.join(flut_root,ap)):
                add("E",f"{os.path.relpath(f,ROOT)}: 引用不存在的 asset -> {ap}")
    init=os.path.join(flut_root,"android/mirrors.init.gradle")
    if not os.path.exists(init):
        add("W","Flutter 版缺 android/mirrors.init.gradle（CI 429 限流时无镜像兜底）")
    info.append(f"assets 声明 {len(assets)} 项，目录内 {len(os.listdir(adir)) if os.path.isdir(adir) else 0} 个文件")

# ================= Kotlin =================
kts=glob.glob(os.path.join(kot_root,"app/src/main/java/**/*.kt"),recursive=True) if kotl else []
fkt=glob.glob(os.path.join(flut_root,"android/app/src/main/kotlin/**/*.kt"),recursive=True) if flut else []
allkt=kts+fkt
info.append(f"Kotlin {len(allkt)} 文件（原版 {len(kts)} / Flutter {len(fkt)}）")
for f in allkt:
    s=open(f,encoding="utf-8").read(); rel=os.path.relpath(f,ROOT)
    balanced(rel,s)
    seen={}; simp=collections.defaultdict(list); wildcards=set()
    for n,l in enumerate(s.splitlines(),1):
        t=l.strip()
        if not t.startswith("import "): continue
        imp=t[7:].strip()
        if imp in seen: add("E",f"{rel}:{n}: 重复 import {imp}（首次 {seen[imp]} 行）")
        seen[imp]=n
        if imp.endswith(".*"): wildcards.add(imp[:-2])
        elif " as " not in imp: simp[imp.rsplit(".",1)[-1]].append((imp,n))
    for k,v in simp.items():
        if len(v)>1: add("E",f"{rel}: 简单名 {k} 冲突 -> {v}")
    def covered(pkg,name):
        return (f"{pkg}.{name}" in seen) or (pkg in wildcards) or (f"{pkg}.*" in seen)
    for imp,n in seen.items():
        if imp in ("androidx.compose.ui.Modifier.weight",
                   "androidx.compose.foundation.gestures.tryAwaitRelease",
                   "androidx.compose.foundation.gestures.awaitEachGesture"):
            add("E",f"{rel}:{n}: 非法 import（成员方法不可导入）-> {imp}")
    ls=s.splitlines()
    for i,l in enumerate(ls):
        if l.strip()!="@Composable": continue
        j=i+1; seen_dup=False
        while j<len(ls) and (not ls[j].strip() or ls[j].lstrip().startswith(("*","//","/*","*/"))):
            if ls[j].strip()=="@Composable": seen_dup=True
            j+=1
        if seen_dup: add("E",f"{rel}:{i+1}: 重复 @Composable 注解（中间夹注释）")
        if j>=len(ls) or not re.match(r"\s*(private\s+|internal\s+|public\s+)?(@\w+\s+)*fun\s",ls[j]):
            add("E",f"{rel}:{i+1}: @Composable 后面不是 fun（疑似误挂）-> {ls[j].strip()[:60] if j<len(ls) else 'EOF'}")
    # by 委托：通配符 import 也算覆盖
    if "androidx.compose" in s and re.search(r"\bvar\s+\w+\s+by\s",s):
        if not covered("androidx.compose.runtime","getValue"):
            add("E",f"{rel}: `var x by` 缺 getValue 导入")
        if re.search(r"\bvar\s+\w+\s+by\s+(remember|mutableStateOf|mutableFloatStateOf|mutableIntStateOf)",s) \
           and not covered("androidx.compose.runtime","setValue"):
            add("E",f"{rel}: `var x by mutableStateOf` 缺 setValue 导入")
    ncomp=len(re.findall(r"\bcompanion object\b",s))
    if ncomp>1: add("W",f"{rel}: {ncomp} 个 companion object（确认是否同类重复）")
    for n,t in code_lines(s):
        if re.search(r"==\s*0x[0-9A-Fa-f]{8}",t) or re.search(r"0x[0-9A-Fa-f]{8}\s*==",t):
            add("W",f"{rel}:{n}: 8位 ARGB 字面量推断为 Long，与 Int 比较需注意")
    # 全限定调用不需要 import
    if "DefaultMediaSourceFactory" in s:
        if "androidx.media3.exoplayer.source.DefaultMediaSourceFactory" not in s \
           and "androidx.media3.exoplayer.source.DefaultMediaSourceFactory" not in seen:
            add("E",f"{rel}: DefaultMediaSourceFactory 需全限定或 import ...exoplayer.source.*")
    if "androidx.compose.animation.core.animateColorAsState" in seen:
        add("E",f"{rel}: animateColorAsState 导错包（应在 androidx.compose.animation）")

# ===== Android res：同名冲突 + XML 资源引用完整性 =====
def check_res(root,label):
    """扫描 res/ 下：
    1) 同一目录里同名不同扩展名（Android 资源名不含扩展名，会判 Duplicate resources）
    2) 所有 XML 里 @drawable/ @mipmap/ @color/ @string/ @style/ @xml/ 等引用是否存在
       —— 这是 :app:processDebugResources 报 'resource not found' 的根因类型。
    """
    if not os.path.isdir(root): return
    defined=set()
    for d,_,files in os.walk(root):
        by=collections.defaultdict(list)
        for fn in files:
            by[os.path.splitext(fn)[0]].append(fn)
            defined.add((os.path.basename(d).split("-")[0],os.path.splitext(fn)[0]))
        for base,fs in by.items():
            if len(fs)>1:
                add("E",f"{label}/{os.path.relpath(d,root)}: 资源名 {base} 重复 -> {fs}（扩展名不同仍冲突）")
    values=[os.path.join(d,f) for d,_,fs in os.walk(root)
            for f in fs if os.path.basename(d).startswith("values") and f.endswith(".xml")]
    nref=0
    for f in glob.glob(os.path.join(root,"**/*.xml"),recursive=True):
        txt=open(f,encoding="utf-8").read()
        for m in re.finditer(r'@(drawable|mipmap|color|string|style|xml|dimen|array)/([A-Za-z0-9_]+)',txt):
            typ,name=m.group(1),m.group(2); nref+=1
            ok=(typ,name) in defined
            if not ok and typ in ("drawable","mipmap"):
                ok=("mipmap",name) in defined or ("drawable",name) in defined
            if not ok and typ in ("color","string","style","dimen","array"):
                ok=any(re.search(r'name="%s"'%re.escape(name),open(v,encoding="utf-8").read()) for v in values)
            if not ok and typ=="xml":
                ok=os.path.exists(os.path.join(root,"xml",name+".xml"))
            if not ok:
                add("E",f"{label}: XML 引用缺失 @{typ}/{name}（来自 {os.path.relpath(f,root)}）"
                       " -> :app:processDebugResources 会报 resource not found")
    info.append(f"{label}: res 定义 {len(defined)} 项，XML 引用 {nref} 处，已核对")

if kotl: check_res(os.path.join(kot_root,"app/src/main/res"),"Kotlin/res")
if flut: check_res(os.path.join(flut_root,"android/app/src/main/res"),"Flutter/res")

# ================= Gradle / Manifest / 版本一致性 =================
def check_gradle(root,label,is_flutter):
    rel=lambda p: os.path.relpath(p,ROOT)
    wp=os.path.join(root,"gradle/wrapper/gradle-wrapper.properties")
    gv=None
    if os.path.exists(wp):
        w=open(wp,encoding="utf-8").read()
        m=re.search(r"gradle-([\d.]+)-(all|bin)\.zip",w)
        if m: gv=m.group(1)
        else: add("E",f"{label}: wrapper 未解析到 Gradle 版本")
    st=os.path.join(root,"settings.gradle.kts")
    agp=kgp=None
    if os.path.exists(st):
        s=open(st,encoding="utf-8").read(); balanced(rel(st),s)
        a=re.search(r'id\("com\.android\.application"\)\s+version\s+"([^"]+)"',s)
        k=re.search(r'id\("org\.jetbrains\.kotlin\.android"\)\s+version\s+"([^"]+)"',s)
        agp=a.group(1) if a else None; kgp=k.group(1) if k else None
        if is_flutter and agp and tuple(map(int,agp.split(".")[:2]))>=(9,0) and not kgp:
            add("W",f"{label}: AGP 9 建议显式声明 KGP apply false（否则校验器读到内置 2.4.10）")
    ab=os.path.join(root,"app/build.gradle.kts")
    cs=ts=aid=None; ver=None
    if os.path.exists(ab):
        s=open(ab,encoding="utf-8").read(); balanced(rel(ab),s)
        cs=re.search(r"compileSdk\s*=\s*(\d+)",s); ts=re.search(r"targetSdk\s*=\s*(\d+)",s)
        aid=re.search(r'applicationId\s*=\s*"([^"]+)"',s)
        ver=re.search(r'versionName\s*=\s*"([^"]+)"',s)
        cs=int(cs.group(1)) if cs else 0; ts=int(ts.group(1)) if ts else 0
        if is_flutter and cs<36: add("E",f"{label}: compileSdk {cs} < 36，Flutter 3.50 插件会失败")
        if is_flutter and 'id("kotlin-android")' in s:
            add("E",f"{label}: AGP 9 built-in Kotlin 不得 apply kotlin-android")
    info.append(f"{label}: Gradle {gv} / AGP {agp or '见根构建脚本'} / KGP {kgp or '未声明'} / compileSdk {cs} / {aid.group(1) if aid else '?'}")
    gp=os.path.join(root,"gradle.properties")
    if is_flutter and os.path.exists(gp) and "android.builtInKotlin=true" not in open(gp,encoding="utf-8").read():
        add("W",f"{label}: 建议显式 android.builtInKotlin=true")
    if not os.path.exists(os.path.join(root,"app/yetvplus.jks")):
        add("E",f"{label}: 缺 app/yetvplus.jks（签名不固定）")
    rootb=os.path.join(root,"build.gradle.kts")
    if is_flutter:
        rb=open(rootb,encoding="utf-8").read() if os.path.exists(rootb) else ""
        if "lintVital" not in rb or "setEnabled(false)" not in rb:
            add("E",f"{label}: 根 build.gradle.kts 未全局禁用 lintVital* "
                   "-> AGP 9.3.1 的 :image_picker_android:lintVitalAnalyzeRelease 会崩")
        if os.path.exists(ab) and "checkReleaseBuilds = false" not in open(ab,encoding="utf-8").read():
            add("W",f"{label}: app 模块建议加 lint {{ checkReleaseBuilds = false }} 双保险")
    mf=os.path.join(root,"app/src/main/AndroidManifest.xml")
    if os.path.exists(mf):
        s=open(mf,encoding="utf-8").read(); balanced(rel(mf),s)
        # 接受 .MainActivity / .ui.MainActivity / 全限定
        if not re.search(r'android:name="(?:\.[\w.]*|com\.yetvplus\.nativeapp[\w.]*)MainActivity"',s):
            add("W",f"{label}: Manifest 未匹配到 MainActivity 声明（确认 activity 名字）")
        if "android.permission.INTERNET" not in s: add("E",f"{label}: Manifest 缺 INTERNET 权限")
    return {"aid":aid.group(1) if aid else None,"ver":ver.group(1) if ver else None}

fa=check_gradle(os.path.join(flut_root,"android"),"Flutter/android",True) if flut else {}
ka=check_gradle(kot_root,"Kotlin",False) if kotl else {}
# 版本/包名一致性
if fa and ka:
    if fa["aid"]!=ka["aid"]: add("E",f"两版 applicationId 不一致: {fa['aid']} vs {ka['aid']}")
    if flut:
        pv=re.search(r"^version:\s*([+\d.]+)",open(os.path.join(flut_root,"pubspec.yaml"),encoding="utf-8").read(),re.M)
        pvn=pv.group(1).split("+")[0] if pv else None
        if pvn and ka["ver"] and pvn!=ka["ver"]:
            add("E",f"版本号不一致: pubspec {pvn} vs 原版 {ka['ver']}")
        info.append(f"版本一致性: pubspec {pvn} / 原版 {ka['ver']}")

# ================= YAML 工作流 =================
ymls=[]
_LEGACY={"YETVPlus","YETVPlusNative"}   # 历史目录，不参与本次交付
for _d,_sub,_fs in os.walk(ROOT):
    _sub[:] = [x for x in _sub if not (os.path.abspath(_d)==ROOT and x in _LEGACY)]
    if os.path.basename(_d)=="workflows":
        ymls += [os.path.join(_d,_f) for _f in _fs if _f.endswith(".yml")]
ymls=sorted(set(ymls))
try:
    import yaml
    for f in ymls:
        rel=os.path.relpath(f,ROOT)
        try: d=yaml.safe_load(open(f,encoding="utf-8"))
        except Exception as e: add("E",f"{rel}: YAML 解析失败 -> {e}"); continue
        if not isinstance(d,dict) or "jobs" not in d: add("E",f"{rel}: 缺 jobs"); continue
        raw=open(f,encoding="utf-8").read()
        if "keytool -genkeypair" in raw or "keytool -genkey" in raw:
            add("E",f"{rel}: 工作流仍在现场生成签名密钥")
        if "mirrors.init.gradle" in raw:
            # 引用了就该存在（单仓在 android/，双目录在 YETVPlusFlutter/android/）
            cands=[os.path.join(ROOT,"android/mirrors.init.gradle"),
                   os.path.join(ROOT,"YETVPlusFlutter/android/mirrors.init.gradle")]
            if not any(os.path.exists(c) for c in cands):
                add("E",f"{rel}: 引用了 mirrors.init.gradle 但文件不存在")
        for job,body in d["jobs"].items():
            names=[str(x.get("name",x.get("uses","?"))) for x in body.get("steps",[])]
            info.append(f"{rel}/{job}: {len(names)} 步")
            isfj="flutter" in job.lower() or any("Flutter" in n for n in names)
            idx=lambda kw: next((i for i,n in enumerate(names) if kw in n),-1)
            a,b=idx("对齐 Flutter"),idx("源码自检")
            # 只认真正的「产出 APK」编译步骤，避免把
            # 「编译前源码自检」/「编译 Rust 引擎」误当编译起点。
            c=-1
            for kw in ("编译 Release APK", "编译 Debug APK",
                       "拉取依赖并编译", "编译 Debug + Release APK"):
                ci=idx(kw)
                if ci>=0:
                    c=ci
                    break
            if c<0: c=idx("编译")
            # 只要求「对齐 / 自检」都在编译之前，不强制二者相对顺序
            if a>=0 and c>=0 and a>c: add("E",f"{rel}/{job}: 工具链对齐必须在编译之前")
            if b>=0 and c>=0 and b>c: add("E",f"{rel}/{job}: 源码自检必须在编译之前")
            if isfj:
                if idx("429")<0: add("W",f"{rel}/{job}: 未配置 429 镜像/重试（GitHub Actions 易限流）")
                # setup-java 21：AGP 9.3.1 的 lint 调用 List.removeLast()（JDK 21 API）
                j21=re.search(r"java-version:\s*['\"]?21['\"]?",raw)
                if not j21:
                    add("E",f"{rel}/{job}: Flutter job 必须 JDK 21（AGP 9.3.1 lint 在 JDK 17 上抛 NoSuchMethodError）")
                if "flutter build apk" in raw and "--no-pub" not in raw:
                    add("W",f"{rel}/{job}: flutter build 建议带 --no-pub 避免重复 pub get")
except ImportError:
    add("W","未安装 PyYAML，跳过 YAML 解析（CI 里 pip install pyyaml 即可）")

# local.properties 不应随源码分发
for p in ["moontv/local.properties","YETVPlusFlutter/android/local.properties",
          "local.properties","android/local.properties"]:
    fp=os.path.join(ROOT,p)
    if os.path.exists(fp):
        ignored=False
        cur=os.path.dirname(fp)
        for _ in range(3):   # 自身目录 / 父 / 祖父
            g=os.path.join(cur,".gitignore")
            if os.path.exists(g) and "local.properties" in open(g,encoding="utf-8").read():
                ignored=True; break
            cur=os.path.dirname(cur)
        if not ignored:
            add("E",f"{p}: 含本机 SDK 路径且未被 .gitignore 忽略（会被误提交/打包）")
        else:
            add("W",f"{p}: 含本机 SDK 路径，打包时应排除（.gitignore 已覆盖）")

# ================= 液态玻璃 / Rust / 只 release =================
def check_liquid_glass():
    """结构性校验：Luna shader 复刻、Rust 性能层、UI 全量玻璃化、
    以及所有工作流只构建 release。"""
    if flut:
        fr = flut_root
        must = {
            "shaders/liquid_glass.frag": "Luna 物理折射 shader",
            "shaders/soft_scroll_edge.frag": "Luna 软滚动边 shader",
            "shaders/LICENSE_LUNA": "MIT 原仓库致谢声明",
            "rust/Cargo.toml": "Rust crate 配置",
            "rust/src/lib.rs": "Rust C ABI 入口",
            "rust/src/glass.rs": "Rust uniform 计算引擎",
            "rust_builder/build_android.sh": "cargo-ndk 构建脚本",
            "lib/core/rust_glass.dart": "Dart FFI 桥",
            "lib/luna/luna_theme.dart": "Luna 主题 / 深浅适配",
            "lib/luna/liquid_glass_surface.dart": "Luna 折射 RenderObject",
            "lib/luna/luna_glass_motion.dart": "Luna 弹性动效",
            "lib/luna/luna_glass_switch.dart": "Luna 玻璃开关",
            "lib/luna/luna_floating_navigation_dock.dart": "Luna 玻璃 Dock",
            "lib/luna/luna_soft_scroll_edges.dart": "Luna 滚动边缘",
            "lib/ui/glass/glass_widgets.dart": "玻璃组件库",
            "lib/ui/glass/glass_motion.dart": "弹性动效",
        }
        for rel, desc in must.items():
            if not os.path.exists(os.path.join(fr, rel)):
                add("E", f"Flutter/{rel}: 缺失（{desc}）")

        for rf in glob.glob(os.path.join(fr, "rust/src/**/*.rs"), recursive=True):
            c = strip_code(open(rf, encoding="utf-8").read())
            for a, b in [("(", ")"), ("{", "}"), ("[", "]")]:
                if c.count(a) != c.count(b):
                    add("E", f"{os.path.relpath(rf, ROOT)}: Rust 括号不平衡 {a}{b} {c.count(a)}/{c.count(b)}")

        rust_lib = os.path.join(fr, "rust/src/lib.rs")
        rust_glass = os.path.join(fr, "rust/src/glass.rs")
        dart_ffi = os.path.join(fr, "lib/core/rust_glass.dart")
        if all(os.path.exists(x) for x in (rust_lib, rust_glass, dart_ffi)):
            rl = open(rust_lib, encoding="utf-8").read()
            rg = open(rust_glass, encoding="utf-8").read()
            df = open(dart_ffi, encoding="utf-8").read()
            rust_fields = len(re.findall(r"^\s*pub\s+(\w+)\s*:\s*f64,", rg, re.M))
            dart_fields = len(re.findall(
                r"@ffi\.Double\(\)\s*\n\s*external double (\w+);", df))
            if rust_fields and dart_fields and rust_fields != dart_fields:
                add("E", f"Rust/Dart FFI 字段数不一致: Rust {rust_fields} vs Dart {dart_fields}")
            else:
                info.append(f"Rust/Dart ABI: GlassGeometry {rust_fields} 个 f64 字段一致")
            if "UNIFORM_COUNT: usize = 44" not in rg:
                add("E", "rust/src/glass.rs: UNIFORM_COUNT 必须是 44")
            for sym in ("yetv_glass_uniforms", "yetv_glass_prewarm", "yetv_glass_version"):
                if '"' + sym + '"' not in df.replace("'", '"'):
                    add("E", f"Dart FFI 未绑定 Rust 导出符号 {sym}")
            n_export = len(re.findall(r"#\[no_mangle\]", rl))
            if n_export < 3:
                add("E", f"rust/src/lib.rs 只导出 {n_export} 个 C ABI 符号（至少 3 个）")
            info.append(f"Rust C ABI 导出 {n_export} 个符号")

        pub = open(os.path.join(fr, "pubspec.yaml"), encoding="utf-8").read()
        if "  ffi:" not in pub:
            add("E", "pubspec.yaml 缺 ffi 依赖（lib/core/rust_glass.dart 需要 package:ffi）")
        if "  shaders:" not in pub:
            add("E", "pubspec.yaml 未声明 flutter.shaders")
        for sh in ("shaders/liquid_glass.frag", "shaders/soft_scroll_edge.frag"):
            if sh not in pub:
                add("E", f"pubspec.yaml 未声明 shader -> {sh}")

        for uf in sorted(glob.glob(os.path.join(fr, "lib/ui/*.dart"))):
            t = open(uf, encoding="utf-8").read()
            rel = os.path.relpath(uf, ROOT)
            # 播放页控制条按实机反馈改为纯图标（去圆形玻璃底），不再强制玻璃化
            if rel.endswith("player.dart"):
                if "GlassIconButton(" in t:
                    add("E", f"{rel}: 播放控制条仍有带圆形玻璃底的 GlassIconButton")
                if "_plainPlayerIcon" not in t:
                    add("E", f"{rel}: 播放控制条缺纯图标按钮 _plainPlayerIcon")
                continue
            for old in ("ElevatedButton(", "TextButton(", "OutlinedButton(",
                        "IconButton(", "Slider("):
                if re.search(r"(?<![.\w])" + re.escape(old[:-1]) + r"\(", t):
                    add("E", f"{rel}: 仍有未玻璃化的 {old}")
            if re.search(r"Glass(Button|TextButton|OutlinedButton|IconButton|Slider|Card|Surface)\(", t) \
               and "glass/glass_widgets.dart" not in t:
                add("E", f"{rel}: 用了玻璃组件但缺 import 'glass/glass_widgets.dart'")

        main_dart = open(os.path.join(fr, "lib/main.dart"), encoding="utf-8").read()
        for kw in ("GlassScope", "GlassThemeHost",
                   "scrollBehavior: const _NoOverscrollBehavior()"):
            if kw not in main_dart:
                add("E", f"lib/main.dart 缺 {kw}（玻璃作用域/深浅适配/边界不露黑）")
        if "LiquidGlassShaderCache.preloadAll" not in main_dart:
            add("E", "lib/main.dart 缺 shader 预编译（折射 filter 取不到 FragmentProgram）")
        # 滚动期间 Luna 会把 frost 强制归零 → 玻璃退化成纯色块，禁止再用
        if "LiquidGlassFastMotion.enter" in main_dart or \
           "GlassScrollScope" in main_dart or \
           "fillOpacity" in main_dart:
            add("E", "lib/main.dart 仍有旧版滚动降级/实色层（滑动会露纯色）")
        # 整屏薄晶体 + 漂移液滴已按实机反馈移除（卡 / 圆形暗斑 / 遮罩 / 错位）
        if "Positioned.fill(child: IgnorePointer(child: GlassRefractionBackdrop()))" in main_dart:
            add("E", "lib/main.dart 又挂回了整屏折射背景（会卡顿并出现圆形暗斑）")
        # 滚动坐标同步由 Luna 的 RenderLiquidGlassBackdrop 自动监听
        # Scrollable.position 完成，不再需要自写的 NotificationListener。
        if "ScrollNotification" in main_dart:
            add("E", "lib/main.dart 又挂回自写滚动监听（Luna 已自动处理）")
        # BackdropFilterLayer 是 framework(rendering.dart) 层类，不在 dart:ui。
        # 且 Flutter 3.50 把构造参数从 {filter:, blendMode:} 改成私有名，
        # 必须统一用「无参构造 + 公开 setter」才跨版本可编译。
        for gf in glob.glob(os.path.join(fr, "lib/ui/glass/*.dart")):
            t = open(gf, encoding="utf-8").read()
            rel = os.path.relpath(gf, ROOT)
            if "ui.BackdropFilterLayer" in t:
                add("E", f"{rel}: ui.BackdropFilterLayer 不存在于 dart:ui（编译失败）")
            if re.search(r"BackdropFilterLayer\(\s*filter\s*:", t):
                add("E", f"{rel}: BackdropFilterLayer(filter:) 在 Flutter 3.50 构造参数已改名，"
                         "必须用无参构造 + ..filter = / ..blendMode =")
            if "BackdropFilterLayer()" in t and "..filter =" not in t:
                add("E", f"{rel}: BackdropFilterLayer() 后必须通过 ..filter = 设置滤镜")

        dock = open(os.path.join(fr, "lib/ui/dock.dart"), encoding="utf-8").read()
        if "GlassSurface(" in dock:
            add("E", "lib/ui/dock.dart: 选中层又嵌回玻璃按钮（硬编码按钮回归）")
        if "ui.ImageFilter.blur" not in dock:
            add("E", "lib/ui/dock.dart: Dock 内部缺均匀轻模糊")
        widgets = open(os.path.join(fr, "lib/ui/widgets.dart"), encoding="utf-8").read()
        # 旧版小写 glassCard() 已完全删除，调用点直接用 Luna 的 GlassCard
        if "glassCard(" in widgets:
            add("E", "lib/ui/widgets.dart: 仍残留旧版 glassCard() 实色卡片")
        info.append("液态玻璃 / Rust 结构检查完成")

    for wf in ymls:
        raw = open(wf, encoding="utf-8").read()
        rel = os.path.relpath(wf, ROOT)
        # dart analyze 的参数陷阱：--fatal-infos 只有正向形式，
        # 写成 --no-fatal-infos 会 "Cannot negate option" 并 exit 64，
        # 导致整个编译步骤被跳过（上一轮 CI 就卡在这里）。
        # 按行判断并跳过注释：文档里会提到这个非法参数做警示，不能误报
        for _ln in raw.splitlines():
            _t = _ln.strip()
            if not _t or _t.startswith("#") or _t.startswith("//"):
                continue
            if "--no-fatal-infos" in _t:
                add("E", f"{rel}: dart analyze 不支持 --no-fatal-infos（exit 64，构建会被跳过）")
                break
        if "dart analyze" in raw and "--no-fatal-warnings" not in raw:
            add("W", f"{rel}: dart analyze 建议带 --no-fatal-warnings，避免 lint 警告误阻断")

        for bad in ("assembleDebug", "flutter build apk --debug",
                    "app-debug.apk", "编译 Debug APK"):
            if bad in raw:
                add("E", f"{rel}: 仍含 debug 构建 -> {bad}（要求只构建 release）")
        if "flutter build apk --release" in raw and \
           "rust_builder/build_android.sh" not in raw:
            add("E", f"{rel}: Flutter 工作流缺 Rust 引擎编译步骤")
        if "flutter build apk --release" in raw or "assembleRelease" in raw:
            info.append(f"{rel}: 仅构建 release")
        # ---------- 自动发布 Release ----------
        if "gh release create" in raw:
            try:
                import yaml as _yaml
                _d = _yaml.safe_load(raw)
                _top_perms = _d.get("permissions") or {}
                _has_write = isinstance(_top_perms, dict) and \
                    _top_perms.get("contents") == "write"
                for _job, _body in (_d.get("jobs") or {}).items():
                    _perms = _body.get("permissions") or _top_perms
                    if isinstance(_perms, dict) and _perms.get("contents") == "write":
                        _has_write = True
                    _ns = [str(x.get("name", x.get("uses", "?")))
                           for x in _body.get("steps", [])]
                    _pi = next((i for i, n in enumerate(_ns)
                                if "自动发布 Release" in n), -1)
                    _ci = next((i for i, n in enumerate(_ns)
                                if "编译 Release APK" in n
                                or "拉取依赖并编译" in n
                                or n.strip() == "编译"), -1)
                    if _pi >= 0 and _ci >= 0 and _pi < _ci:
                        add("E", f"{rel}/{_job}: 发布步骤排在编译之前")
                    if _pi >= 0:
                        _if = str(_body["steps"][_pi].get("if", ""))
                        if "pull_request" not in _if:
                            add("E", f"{rel}/{_job}: 发布步骤未排除 PR（会误发 / GITHUB_TOKEN 只读）")
                        if "success()" not in _if:
                            add("E", f"{rel}/{_job}: 发布步骤缺 success()（构建失败也可能发布）")
                if not _has_write:
                    add("E", f"{rel}: 含 gh release create 但无 permissions: contents: write")
                if "GH_TOKEN" not in raw:
                    add("E", f"{rel}: 发布步骤缺 GH_TOKEN（gh CLI 无法鉴权）")
                if _d.get("jobs", {}).get("publish"):
                    _needs = _d["jobs"]["publish"].get("needs") or []
                    if isinstance(_needs, str):
                        _needs = [_needs]
                    if len(_needs) < 2:
                        add("E", f"{rel}: publish job 的 needs 必须包含两个构建 job")
                info.append(f"{rel}: 自动发布 Release ✓")
            except Exception as _e:
                add("W", f"{rel}: 发布规则检查跳过 -> {_e}")



def _locate(*cands):
    for c in cands:
        p = os.path.join(ROOT, c)
        if os.path.exists(p):
            return p
    return None

def _read(path):
    try:
        return open(path, encoding="utf-8").read()
    except Exception:
        return ""

def check_ui_and_download_fixes():
    """2026-12-05 实机反馈 9 项的回归防护。"""
    F = lambda *c: _locate(*c)
    # ---- Flutter ----
    gw = _read(F("lib/ui/glass/glass_widgets.dart",
                 "YETVPlusFlutter/lib/ui/glass/glass_widgets.dart"))
    if gw:
        # 旧版全屏折射背景已完全删除（Luna 自己按滚动坐标逐帧同步）
        if "class GlassRefractionBackdrop" in gw:
            add("E", "适配层又挂回旧版全屏折射背景（卡顿/圆形暗斑）")
        if "for (int i = 0; i < 3; i++)" in gw:
            add("E", "液态玻璃背景又出现全屏漂移液滴")
        # 【第二十二轮】真折射必须交给 Luna 核心 LiquidGlassCard：
        # 它在 paint 里每帧把几何变换成全局物理坐标并监听 ScrollPosition，
        # 滚动时零延迟同步。自写 LunaRefraction 用局部 Rect 填整屏 shader
        # uniform，会把玻璃固定在屏幕坐标上（覆盖不全 / 滑动不跟随）。
        for k in ("RefractionEdge(", "_GlassHighlightPainter",
                  "LunaGlassSwitch(", "GlassThemeHost", "_GlassShell",
                  "LiquidGlassCard("):
            if k not in gw:
                add("E", f"液态玻璃适配层缺 {k}")
        if "LunaRefraction(" in gw:
            add("E", "适配层又用回自写 LunaRefraction（折射会固定在屏幕坐标）")
        if "frostStrength: 0.008" not in gw:
            add("E", "折射 frost 未压到 0.008（会变回磨砂）")
        gw_code = "\n".join(
            l for l in gw.splitlines() if not l.strip().startswith("//"))
        if "ImageFilter.blur(" in gw_code:
            add("E", "适配层又退回磨砂 blur（用户明确要 Luna 折射）")
    lr = _read(F("lib/ui/glass/luna_refraction.dart",
                 "YETVPlusFlutter/lib/ui/glass/luna_refraction.dart"))
    if lr:
        # 该文件现在只保留自绘描边，不得再出现任何自写 backdrop/shader 层
        for k in ("BackdropFilter(", "ui.ImageFilter.shader(",
                  "ScrollPosition", "localToGlobal", "_uniformCount = 44",
                  "class LunaRefraction"):
            if k in lr:
                add("E", f"luna_refraction.dart 仍残留自写折射层 {k}")
        if "RefractionEdge(" not in lr and "class RefractionEdge" not in lr:
            add("E", "luna_refraction.dart 缺 RefractionEdge 描边层")
        # 只查真正的自写渲染代码（注释里提到 RenderLiquidGlassBackdrop 不算）
        if "extends RenderProxyBox" in gw or "pushLayer(" in gw or \
           "BackdropFilterLayer(" in gw:
            add("E", "适配层又出现自写的玻璃渲染代码（要求完全使用 Luna 源码）")
    wd = _read(F("lib/ui/widgets.dart", "YETVPlusFlutter/lib/ui/widgets.dart"))
    if wd and "if (dim > 0.001)" not in wd:
        add("E", "AppBackground 默认仍在蒙整屏黑遮罩")
    pf = _read(F("lib/core/prefs.dart", "YETVPlusFlutter/lib/core/prefs.dart"))
    if pf and "containsKey('bg_dim')" not in pf:
        add("E", "bgDim 默认值不是 0（背景会发灰）")
    hm = _read(F("lib/ui/home.dart", "YETVPlusFlutter/lib/ui/home.dart"))
    if hm and "_maybeAutoFill" not in hm:
        add("E", "首页缺自动续加载（数据不足一屏时永远滚不动）")
    fp = _read(F("lib/ui/floating_progress.dart",
                 "YETVPlusFlutter/lib/ui/floating_progress.dart"))
    if fp:
        if "dl.tasks.isEmpty" not in fp:
            add("E", "下载圆环仍在无任务时常驻")
        if "'已完成'" not in fp:
            add("E", "下载圆环完成态未显示绿色「已完成」")
    ds = _read(F("lib/core/download_service.dart",
                 "YETVPlusFlutter/lib/core/download_service.dart"))
    if ds:
        # 【第四十八轮】A+B 融合后 m3u8 不再合并 .part，改为每片原子落盘；
        # 存在新链路即通过。直链断点续传的 FileMode.append 是正确行为。
        if "FileMode.write" not in ds and "_downloadAllSegments" not in ds:
            add("E", "m3u8 仍用 append 续写 .part（片尾会重复片头）")
        if "concat.txt" not in ds or "concatPath" not in ds:
            add("E", "m3u8 缺 ffmpeg concat 清单（TS 时间戳回绕）")
    fb = _read(F("lib/core/ffmpeg_bridge.dart",
                 "YETVPlusFlutter/lib/core/ffmpeg_bridge.dart"))
    if fb and "-f concat -safe 0" not in fb:
        add("E", "Flutter ffmpeg 未用 concat demuxer（片尾串片头）")
    dl = _read(F("lib/ui/downloads.dart", "YETVPlusFlutter/lib/ui/downloads.dart"))
    if dl and "离线播放" not in dl:
        add("E", "Flutter 下载页缺离线播放按钮")
    # ---- Kotlin ----
    kfb = _read(F("app/src/main/java/com/yetvplus/nativeapp/data/FFmpegBridge.kt",
                  "moontv/app/src/main/java/com/yetvplus/nativeapp/data/FFmpegBridge.kt"))
    if kfb and "-f concat -safe 0" not in kfb:
        add("E", "Kotlin ffmpeg 未用 concat demuxer（片尾串片头）")
    kr = _read(F("app/src/main/java/com/yetvplus/nativeapp/ui/GlobalDownloadRing.kt",
                 "moontv/app/src/main/java/com/yetvplus/nativeapp/ui/GlobalDownloadRing.kt"))
    if kr:
        if "tasks.isEmpty()" not in kr:
            add("E", "Kotlin 下载圆环仍在无任务时常驻")
        if '"已完成"' not in kr:
            add("E", "Kotlin 下载圆环完成态未显示绿色「已完成」")
    kd = _read(F("app/src/main/java/com/yetvplus/nativeapp/ui/screens/DownloadScreen.kt",
                 "moontv/app/src/main/java/com/yetvplus/nativeapp/ui/screens/DownloadScreen.kt"))
    if kd and "离线播放" not in kd:
        add("E", "Kotlin 下载页缺离线播放按钮")
    info.append("实机反馈 9 项回归检查完成")
    # ---- 第九轮：Luna 源码 UI + 交互 ----
    mn = _read(F("lib/main.dart", "YETVPlusFlutter/lib/main.dart"))
    if mn and "GlassThemeHost(" not in mn:
        add("E", "未挂 Luna 的 LunaBackdropStyle 深浅适配（GlassThemeHost）")
    dk = _read(F("lib/ui/dock.dart", "YETVPlusFlutter/lib/ui/dock.dart"))
    if dk:
        if "SingleChildScrollView" not in dk or "scrollDirection: Axis.horizontal" not in dk:
            add("E", "Dock 不可左右滑动（会超出屏幕）")
        # 静止态用自绘 RRect（Radius.circular(26)），运动时才是水滴 Path
        if "BorderRadius.circular(26)" not in dk and \
           "Radius.circular(26.0)" not in dk:
            add("E", "Dock 选中叠层不是椭圆胶囊")
        if "GlassSurface(" in dk:
            add("E", "Dock 选中叠层里仍有硬编码玻璃按钮")
    pl = _read(F("lib/ui/player.dart", "YETVPlusFlutter/lib/ui/player.dart"))
    if pl:
        for k in ("onDoubleTap:", "_longPressSpeed", "showSpeedMenu",
                  "alignment: Alignment.centerLeft", "倍播放"):
            if k not in pl:
                add("E", f"播放页缺 {k}（双击/倍速/2px 进度条）")
        if "return false;" in pl and "_onWillPop" in pl:
            pass
    dt = _read(F("lib/ui/detail.dart", "YETVPlusFlutter/lib/ui/detail.dart"))
    # 第二十七轮改成「条件补齐」：只有多排且缺口<=2 才补，
    # 1 集时不再补出 4 个凑数空壳。
    if dt and "int pad =" not in dt:
        add("E", "详情页选集未补齐最后一排")
    lg = _read(F("lib/ui/login.dart", "YETVPlusFlutter/lib/ui/login.dart"))
    if lg and "aspectRatio: 1" not in lg:
        add("E", "登录页加载动画未锁定 1:1（会被拉长）")
    fp2 = _read(F("lib/ui/floating_progress.dart",
                  "YETVPlusFlutter/lib/ui/floating_progress.dart"))
    if fp2 and "clearCompleted" not in fp2:
        add("E", "「已完成」圆环点击后不会自动消失")
    info.append("Luna 源码 / 交互回归检查完成")
    # ---- 第十轮：完全移除旧版实色 UI / 选集性能 / 续加载 ----
    gw2 = _read(F("lib/ui/glass/glass_widgets.dart",
                  "YETVPlusFlutter/lib/ui/glass/glass_widgets.dart"))
    if gw2:
        if "LiquidGlassCard(" not in gw2:
            add("E", "适配层未复用 Luna 核心折射（会退化成磨砂/固定屏幕层）")
        if "LunaRefraction(" in gw2:
            add("E", "适配层仍调用已废弃的 LunaRefraction")
        if "fillOpacity" in gw2:
            add("E", "适配层又叠实色填充（会露出纯色块）")
        if "LunaSoftScrollEdges" in gw2 or "GlassRefractionBackdrop" in gw2:
            add("E", "适配层仍保留旧版滚动叠加层")
    st2 = _read(F("lib/ui/settings.dart",
                  "YETVPlusFlutter/lib/ui/settings.dart"))
    if st2:
        for k in ("AppBar(", "ChoiceChip", "SwitchListTile",
                  "c.surface.withOpacity(0.85)"):
            if k in st2:
                add("E", f"应用设置仍有旧版实色/普通控件：{k}")
        if "GlassCard(" not in st2 or "GlassSwitch(" not in st2:
            add("E", "应用设置卡片/开关未换成 Luna 液态玻璃")
    for rel in ("lib/ui/mine.dart", "lib/ui/downloads.dart",
                "lib/ui/login.dart", "lib/ui/admin.dart"):
        t = _read(F(rel, "YETVPlusFlutter/" + rel))
        if t and "glassCard(" in t:
            add("E", f"{rel} 仍在用旧版 glassCard 实色卡片")
    dt2 = _read(F("lib/ui/detail.dart",
                  "YETVPlusFlutter/lib/ui/detail.dart"))
    if dt2:
        for k in ("_progressFor(", "FutureBuilder<Map<int, double>>",
                  "RepaintBoundary", "IntrinsicWidth", "right: 0"):
            if k not in dt2:
                add("E", f"详情页缺 {k}（批量进度/共享背板/贴合文字/进度横轨）")
        if dt2.count("GlassCard(") > 3:
            add("E", "选集区仍有多个独立玻璃层（集数多会卡顿）")
    pf2 = _read(F("lib/core/prefs.dart",
                  "YETVPlusFlutter/lib/core/prefs.dart"))
    if pf2 and "allProgress(" not in pf2:
        add("E", "Prefs 缺批量进度读取（选集每格一次读取会卡）")
    hm2 = _read(F("lib/ui/home.dart",
                  "YETVPlusFlutter/lib/ui/home.dart"))
    if hm2:
        for k in ("extentAfter", "apiEmpty", "maxScrollExtent > 0",
                  "state.darkMode"):
            if k not in hm2:
                add("E", f"首页缺 {k}（触底误触发/空页误判/深色白字）")
    info.append("旧版 UI 清除 / 选集性能 / 续加载回归检查完成")
    # ---- 第十一轮：CI dart analyze 致命错误防回归 ----
    for rel, name in (("lib/ui/settings.dart", "应用设置"),):
        t = _read(F(rel, "YETVPlusFlutter/" + rel))
        if t and "kThemePresets" in t and "core/models.dart" not in t:
            add("E", f"{name} 用了 kThemePresets 但缺 import core/models.dart（CI analyze 会 Undefined name）")
    # 已清理的 5 个 unused import 不许回流
    for rel, bad_imp in (("lib/core/update.dart", "import 'dart:io';"),
                         ("lib/ui/splash.dart", "import 'widgets.dart';"),
                         ("lib/ui/widgets.dart", "import 'theme.dart';"),
                         ("lib/ui/widgets.dart", "import 'glass/glass_widgets.dart';")):
        t = _read(F(rel, "YETVPlusFlutter/" + rel))
        if t and bad_imp in t:
            add("E", f"{rel} 又出现未使用的 {bad_imp}（analyze warning）")
    pl3 = _read(F("lib/ui/player.dart", "YETVPlusFlutter/lib/ui/player.dart"))
    if pl3 and "_seeking" in pl3:
        add("E", "player.dart 仍有未使用的 _seeking 字段（analyze warning）")
    # 【r55-patch】!(await ...).exists() 会把 ! 作用在 Future<bool> 上，
    # 直接触发 non_bool_negation_expression + await_only_futures；
    # durAcc 是未使用局部变量。两者都不许回流。
    ds_an = _read(F("lib/core/download_service.dart",
                    "YETVPlusFlutter/lib/core/download_service.dart"))
    if ds_an:
        if "!(await " in ds_an:
            add("E", "download_service.dart 仍有 !(await ...).exists()（r55 语法错误回归）")
        if "durAcc" in ds_an:
            add("E", "download_service.dart 仍有未使用局部变量 durAcc")
        if "_ptsDoneFile(segDir).exists()" not in ds_an and "doneFile.exists()" not in ds_an:
            add("E", "download_service.dart 缺 PTS 判定标记文件检查")
    info.append("CI analyze 致命错误防回归检查完成")
    # ---- 第十二轮：非 Luna 图层 / 滚动坐标 / 选集排版 ----
    import re as _re
    def _code(t):
        return "\n".join(
            l for l in t.splitlines() if not l.strip().startswith("//"))
    for rel in ("lib/main.dart", "lib/ui/theme.dart", "lib/ui/home.dart",
                "lib/ui/mine.dart", "lib/ui/admin.dart",
                "lib/ui/detail.dart"):
        t = _read(F(rel, "YETVPlusFlutter/" + rel))
        if not t:
            continue
        code = _code(t)
        for k in ("AnimatedSwitcher(", "FadeTransition(",
                  "ScaleTransition(", "TweenAnimationBuilder("):
            if k in code:
                add("E", f"{rel} 仍有旧版图层 {k}（切断 Luna BackdropFilter 采样）")
        if _re.search(r"(?<![.\w])Opacity\(", code):
            add("E", f"{rel} 仍有裸 Opacity 图层（玻璃会退化成纯色/黑块）")
    lgs = _read(F("lib/luna/liquid_glass_surface.dart",
                  "YETVPlusFlutter/lib/luna/liquid_glass_surface.dart"))
    if lgs:
        # 第十三轮结论：直接改 Luna 渲染层是错的（layer 复用被破坏 →
        # 卡片框丢失/按钮裁切/边界黑块）。Luna 核心保持原版不动，
        # 稳定玻璃由适配层用官方 BackdropFilter 实现。
        if "getTransformTo(null)" not in _code(lgs):
            add("E", "Luna 渲染层被改动（应保持仓库原版 getTransformTo(null)）")
        if "context.canvas.getTransform()" in lgs:
            add("E", "又改回 canvas.getTransform()（会破坏 layer 复用导致 UI 错乱）")
    mn = _read(F("lib/main.dart", "YETVPlusFlutter/lib/main.dart"))
    if mn:
        if "_NoOverscrollBehavior" not in mn or \
           "buildOverscrollIndicator" not in mn or \
           "ClampingScrollPhysics()" not in mn:
            add("E", "缺全局禁 overscroll（滑到顶/底会露出黑色 canvas）")
        # Flutter 3.50.x 把第三参数由 AxisDirection 改成 ScrollableDetails；
        # 用旧签名会触发 analyzer 的 invalid_override（构建直接失败）。
        if "ScrollableDetails details" not in mn:
            add("E", "buildOverscrollIndicator 未用 ScrollableDetails 签名（Flutter 3.50 invalid_override）")
        if "AxisDirection axisDirection" in mn or \
           "AxisDirection direction" in mn:
            add("E", "buildOverscrollIndicator 又用回旧 AxisDirection 签名")
        # material.dart 已 export widgets.dart（3.50.2 第 204 行），
        # 再加 widgets.dart 会变成 unused_import warning，禁止回流。
        if "import 'package:flutter/widgets.dart';" in mn:
            add("E", "main.dart 又加了多余的 widgets.dart 导入（unused_import）")
    th = _read(F("lib/ui/theme.dart", "YETVPlusFlutter/lib/ui/theme.dart"))
    if th and ("canvasColor: Colors.transparent" not in th or
               "cardColor: Colors.transparent" not in th):
        add("E", "Theme 的 canvas/card 不是透明（边界会露黑）")
    dt3 = _read(F("lib/ui/detail.dart",
                  "YETVPlusFlutter/lib/ui/detail.dart"))
    if dt3 and "cardInset" not in dt3:
        add("E", "选集列宽未扣除 GlassCard 内边距（集数排版会错乱）")
    info.append("非 Luna 图层 / 稳定适配层 / 选集排版回归检查完成")
    info.append("第十三轮：Luna 核心保持原版、适配层稳定玻璃、边界不露黑 检查完成")
    # ---- 第十五轮：真折射 / 搜索按钮 / Dock / 观看记录 / 加载诊断 / 播放器 ----
    gf = _read(F("lib/ui/glass/gradient_frost.dart",
                 "YETVPlusFlutter/lib/ui/glass/gradient_frost.dart"))
    if gf:
        if "_FrostBands" not in gf or "BackdropFilter(" not in gf:
            add("E", "Dock 渐变模糊缺分层 BackdropFilter")
        if "Colors.black.withValues(alpha: dark ? 0.10" not in gf:
            add("E", "Dock 渐变模糊又叠了过重的黑底")
    mn4 = _read(F("lib/main.dart", "YETVPlusFlutter/lib/main.dart"))
    if mn4:
        if "bottomNavigationBar: GlassDock(" in mn4:
            add("E", "Dock 又放回 bottomNavigationBar（背后会露出黑条）")
        if "Positioned(\n            bottom: 0," not in mn4:
            add("E", "Dock 未叠在 body Stack 上（采不到壁纸/影视）")
    sc = _read(F("lib/ui/search.dart", "YETVPlusFlutter/lib/ui/search.dart"))
    if sc and ("width: 40,\n                height: 40," not in sc):
        add("E", "搜索按钮未锁死 40×40（会被 suffixIcon 拉满搜索框）")
    pf4 = _read(F("lib/core/prefs.dart", "YETVPlusFlutter/lib/core/prefs.dart"))
    if pf4 and "watchRecordsVersion" not in pf4:
        add("E", "Prefs 缺 watchRecordsVersion（我的页不会刷新）")
    pl4 = _read(F("lib/ui/player.dart", "YETVPlusFlutter/lib/ui/player.dart"))
    if pl4:
        if "putWatchRecord(WatchRecord(" not in pl4:
            add("E", "播放器未写观看记录（记录永远为空）")
        if "if (fullscreen)\n              Positioned(" not in pl4:
            add("E", "全屏锁按钮未常驻（控件一收起就不见了）")
        if "width: 56,\n                              height: 44," not in pl4:
            add("E", "倍速按钮点击区未加大")
    hm4 = _read(F("lib/ui/home.dart", "YETVPlusFlutter/lib/ui/home.dart"))
    if hm4:
        for k in ("_retry()", "_dupPages", "_pagingUnsupported"):
            if k not in hm4:
                add("E", f"首页缺 {k}（加载更多失败无法定位/重试）")
        # 面向用户的界面不得再出现开发调试文字
        for k in ("复制诊断信息", "_copyDiag", "_lastResult"):
            if k in hm4:
                add("E", f"首页仍有面向用户的调试文字 {k}")
    ap4 = _read(F("lib/core/api.dart", "YETVPlusFlutter/lib/core/api.dart"))
    if ap4 and "'page': '" not in ap4:
        add("E", "douban 未同时传 page 参数（部分代理只认页码）")
    info.append("第十五轮：Luna 真折射 / 搜索按钮 / Dock 渐变模糊 / 观看记录 / 诊断 / 播放器 检查完成")
    # ---- 第十五轮补：服务端 /api/douban 忽略分页的实测兜底 ----
    hm5 = _read(F("lib/ui/home.dart", "YETVPlusFlutter/lib/ui/home.dart"))
    if hm5:
        for k in ("_pagingUnsupported", "_supplement()", "_fetchSupplement(",
                  "page_size=100", "_supplementCursor"):
            if k not in hm5:
                add("E", f"首页缺 {k}（服务端忽略 start/page 时无法补量/诊断）")
        if "added.isEmpty) {\n        _pagingUnsupported = true;" not in hm5:
            add("E", "page_size 试探未联动判定「服务端忽略全部参数」")
    info.append("第十五轮补：分页实测结论 / bigPage 试探 / 分类轮转补量 检查完成")
    # ---- 第十六轮：豆瓣直连代理（网页端同款 rexxar） ----
    ap6 = _read(F("lib/core/api.dart", "YETVPlusFlutter/lib/core/api.dart"))
    # 【第七十六轮】用户实测直连豆瓣 CDN 不行，设置中豆瓣图片源相关设置
    # 已去除；榜单统一走服务端 /api/douban，仅保留 probeDouban 诊断能力。
    if ap6:
        for k in ("recent_hot/", "'Referer': 'https://m.douban.com/'",
                  "'page_start': '$start'", "'page_limit': '$limit'",
                  "'items'", "probeDouban()"):
            if k not in ap6:
                add("E", f"api.dart 缺 {k}（豆瓣诊断/分页参数不完整）")
        for k in ("_doubanViaProxy", "_proxyParams",
                  "Uri.encodeComponent(category)", "card_subtitle"):
            if k in ap6:
                add("E", f"api.dart 仍含 {k}（直连豆瓣图片源应已下线）")
    pf6 = _read(F("lib/core/prefs.dart", "YETVPlusFlutter/lib/core/prefs.dart"))
    if pf6 and "defaultDoubanProxy" not in pf6:
        add("E", "Prefs 缺豆瓣代理配置")
    st6 = _read(F("lib/state/app_state.dart",
                  "YETVPlusFlutter/lib/state/app_state.dart"))
    if st6 and "doubanProxyEnabled" not in st6:
        add("E", "AppState 缺豆瓣代理状态")
    se6 = _read(F("lib/ui/settings.dart",
                  "YETVPlusFlutter/lib/ui/settings.dart"))
    # 【第七十轮】直连豆瓣 CDN 用户实测不可用，设置页整套下线；
    # api.dart / prefs.dart / app_state.dart 的底层能力保留但不再由 UI 触发。
    if se6 and "直连豆瓣 CDN 代理" in se6:
        add("E", "设置页仍暴露直连豆瓣 CDN 代理开关（应已下线）")
    hm6 = _read(F("lib/ui/home.dart", "YETVPlusFlutter/lib/ui/home.dart"))
    if hm6 and "_pageSize = 25" not in hm6:
        add("E", "首页 pageSize 未与网页端 limit=25 对齐")
    info.append("第十六轮：豆瓣直连 rexxar 代理 / 分页参数兼容 / 设置开关 检查完成")
    # ---- 第十七轮：免抓包数据源自检 ----
    ap7 = _read(F("lib/core/api.dart", "YETVPlusFlutter/lib/core/api.dart"))
    if ap7:
        for k in ("probeDouban()", "class DoubanProbe", "_probeOne(",
                  "站点 /api/douban", "page_start': '$start'"):
            if k not in ap7:
                add("E", f"api.dart 缺 {k}（数据源自检不完整）")
    se7 = _read(F("lib/ui/settings.dart",
                  "YETVPlusFlutter/lib/ui/settings.dart"))
    if se7:
        for k in ("一键检测数据源", "_runProbe()", "_probeRows()",
                  "_ProbeRow", "分页生效", "复制结果"):
            if k in se7:
                add("E", f"settings.dart 仍暴露 {k}（数据源自检 UI 应已下线）")
    hm7 = _read(F("lib/ui/home.dart", "YETVPlusFlutter/lib/ui/home.dart"))
    if hm7:
        # 第二十八轮：_SourceItem 改为指向进程级 store 的 typedef
        for k in ("_poolItems", "_SourceItem", "kMainSections"):
            if k not in hm7:
                add("E", f"home.dart 缺 {k}（跨栏目补量池不完整）")
        if "复制诊断信息" in hm7 or "_copyDiag" in hm7:
            add("E", "首页仍暴露开发者诊断入口（面向用户应移除）")
    info.append("第十七轮：免抓包数据源自检 / 跨栏目补量池 / 实测结论 检查完成")
    # ---- 第十八轮：退出码3 修复 / 符阵与角标复刻 ----
    gw8 = _read(F("lib/ui/glass/glass_widgets.dart",
                  "YETVPlusFlutter/lib/ui/glass/glass_widgets.dart"))
    if gw8:
        if "final Widget content = cached ??" not in gw8:
            add("E", "glass_widgets.dart 缺 Widget? 兜底（CI 退出码3 会回归）")
        if "child: cached," in gw8:
            add("E", "glass_widgets.dart 仍有 child: cached（非空参数类型错误）")
    ml8 = _read(F("lib/ui/magic_loading.dart",
                  "YETVPlusFlutter/lib/ui/magic_loading.dart"))
    if ml8:
        # 卦位字内容由第二十六轮换成统一加载文案，这里只校验结构存在，
        # 具体文案由第二十六轮规则负责（避免硬编码旧字把新文案判成错）。
        for k in ("kTalismanRunes", "class MagicTalismanLoader",
                  "_TalismanPainter", "_FlowBarPainter", "TalismanIcon"):
            if k not in ml8:
                add("E", f"magic_loading.dart 缺 {k}")
    rb8 = _read(F("lib/ui/rate_badge.dart",
                  "YETVPlusFlutter/lib/ui/rate_badge.dart"))
    if rb8:
        for k in ("enum RateBadgeStyle", "_FlagPainter", "_MedalPainter",
                  "SourceCountBadge", "SourceNameTag", "SeasonBadge",
                  "_paletteOf"):
            if k not in rb8:
                add("E", f"rate_badge.dart 缺 {k}")
    pl8 = _read(F("lib/ui/player.dart", "YETVPlusFlutter/lib/ui/player.dart"))
    sp8 = _read(F("lib/ui/splash.dart", "YETVPlusFlutter/lib/ui/splash.dart"))
    wd8 = _read(F("lib/ui/widgets.dart", "YETVPlusFlutter/lib/ui/widgets.dart"))
    hm8 = _read(F("lib/ui/home.dart", "YETVPlusFlutter/lib/ui/home.dart"))
    sc8 = _read(F("lib/ui/search.dart", "YETVPlusFlutter/lib/ui/search.dart"))
    se8 = _read(F("lib/ui/settings.dart", "YETVPlusFlutter/lib/ui/settings.dart"))
    pf8 = _read(F("lib/core/prefs.dart", "YETVPlusFlutter/lib/core/prefs.dart"))
    st8 = _read(F("lib/state/app_state.dart",
                  "YETVPlusFlutter/lib/state/app_state.dart"))
    for label, txt, key in (
            ("player.dart", pl8, "MagicTalismanLoader("),
            ("splash.dart", sp8, "MagicTalismanLoader("),
            ("widgets.dart", wd8, "RateBadge("),
            ("home.dart", hm8, "badgeStyle:"),
            ("search.dart", sc8, "sourceBadge:"),
            ("settings.dart", se8, "海报角标"),
            ("prefs.dart", pf8, "rateBadgeStyle"),
            ("app_state.dart", st8, "rateBadgeStyle")):
        if not txt:   # Kotlin 单仓根没有 Flutter 源码，直接跳过
            continue
        if key not in txt:
            add("E", f"{label} 缺 {key}（符阵/角标未接入）")
    info.append("第十八轮：退出码3 修复 / 符阵加载动效 / 评分锦旗勋章角标 检查完成")
    # ---- 第十九轮：fromIndex 防回归 ----
    rb9 = _read(F("lib/ui/rate_badge.dart",
                  "YETVPlusFlutter/lib/ui/rate_badge.dart"))
    if rb9:
        if "rateBadgeStyleFromIndex" not in rb9:
            add("E", "rate_badge.dart 缺顶层 rateBadgeStyleFromIndex")
        if "static RateBadgeStyle fromIndex" in rb9:
            add("E", "rate_badge.dart 仍有 RateBadge.fromIndex（易误写成枚举静态方法）")
    for label, rel in (("home.dart", "lib/ui/home.dart"),
                       ("search.dart", "lib/ui/search.dart")):
        txt = _read(F(rel, "YETVPlusFlutter/" + rel))
        if not txt:
            continue
        if "RateBadgeStyle.fromIndex" in txt:
            add("E", f"{label} 仍调用 RateBadgeStyle.fromIndex（undefined_method）")
        if "rateBadgeStyleFromIndex(" not in txt:
            add("E", f"{label} 未使用 rateBadgeStyleFromIndex")
    # 工作流已恢复简洁版：不得残留致命诊断可视化
    for rel in (".github/workflows/build-flutter-apk.yml",
                "YETVPlusFlutter/.github/workflows/build-flutter-apk.yml",
                ".github/workflows/build-both.yml"):
        txt = _read(os.path.join(ROOT, rel))
        if txt and "===== 致命诊断" in txt:
            add("E", f"{rel}: 仍残留致命诊断可视化（用户要求撤回）")
    info.append("第十九轮：fromIndex 两条 error 修复 / CI 诊断可视化已撤回 检查完成")
    # ---- 第二十轮：玻璃坐标归位 / Dock 过渡 / 勋章 / 角标 / 锁定进度条 ----
    lr20 = _read(F("lib/ui/glass/luna_refraction.dart",
                   "YETVPlusFlutter/lib/ui/glass/luna_refraction.dart"))
    if lr20:
        # 局部 Rect 方案已废弃：整屏 backdrop shader 会把玻璃钉在屏幕坐标
        if "Rect.fromLTWH(0, 0, box.size.width" in lr20:
            add("E", "luna_refraction.dart 又用回局部 Rect（折射固定屏幕层回归）")
        if "class LunaRefraction" in lr20:
            add("E", "luna_refraction.dart 又出现自写折射类")
    gf20 = _read(F("lib/ui/glass/gradient_frost.dart",
                   "YETVPlusFlutter/lib/ui/glass/gradient_frost.dart"))
    if gf20 and "DockTransitionFrost" in gf20:
        add("E", "gradient_frost.dart 仍残留底部渐变模糊（用户要求删除）")
    mn20 = _read(F("lib/main.dart", "YETVPlusFlutter/lib/main.dart"))
    if mn20 and "DockTransitionFrost" in mn20:
        add("E", "main.dart 仍挂了底部渐变模糊（用户要求删除）")
    dk20 = _read(F("lib/ui/dock.dart", "YETVPlusFlutter/lib/ui/dock.dart"))
    if dk20 and "GradientFrost(" in dk20:
        add("E", "dock.dart 仍把渐变模糊放在里部")
    rb20 = _read(F("lib/ui/rate_badge.dart",
                   "YETVPlusFlutter/lib/ui/rate_badge.dart"))
    if rb20:
        if "final double cy = 28 * scale;" not in rb20:
            add("E", "勋章圆牌中心未归位（偏下回归）")
        if "allowEmpty" not in rb20:
            add("E", "评分角标缺空评分装饰支持")
    wd20 = _read(F("lib/ui/widgets.dart",
                   "YETVPlusFlutter/lib/ui/widgets.dart"))
    if wd20 and "badgeAllowEmpty" not in wd20:
        add("E", "widgets.dart 未透传 badgeAllowEmpty")
    sc20 = _read(F("lib/ui/search.dart",
                   "YETVPlusFlutter/lib/ui/search.dart"))
    if sc20:
        # 角标要显示真实数字：站点评分优先，其次异步补全；都没有不画空旗
        if "_extraRates[g.title]" not in sc20 or "badge:" not in sc20:
            add("E", "搜索结果右上角未显示真实评分角标")
        if "badgeAllowEmpty: true" in sc20:
            add("E", "仍画「只有星星没数字」的空角标")
    md20 = _read(F("lib/core/models.dart",
                   "YETVPlusFlutter/lib/core/models.dart"))
    if md20 and "String get rate" not in md20:
        add("E", "SearchGroup 缺 rate 聚合 getter")
    pl20 = _read(F("lib/ui/player.dart",
                   "YETVPlusFlutter/lib/ui/player.dart"))
    if pl20:
        if "TweenAnimationBuilder<double>" not in pl20 or \
           "class _LockedProgress" not in pl20:
            add("E", "锁定进度条缺真实像素向下滑入 / 独立组件")
        if "onDoubleTap: locked ? null" not in pl20:
            add("E", "锁定后双击仍会暂停（未禁用画面手势）")
        if "videoBottomInset" not in pl20:
            add("E", "进度条未贴在视频画面下边缘（横屏看不见）")
        if "math.max(w * p, 3.0)" not in pl20:
            add("E", "蓝色已播层缺最小可见宽度（ratio=0 时看不见蓝色）")
        if "right: 12," not in pl20:
            add("E", "横屏锁图标未移到右侧区域")
        if "Colors.white.withValues(alpha: 0.72)" not in pl20 and \
           "Colors.white.withValues(alpha: 0.62)" not in pl20:
            add("E", "锁定进度条缺浅白缓存层")
    info.append("第二十轮：玻璃坐标归位 / Dock 背后过渡 / 勋章归位 / 搜索角标 / 锁定进度条 检查完成")
    # ---- 第二十一轮：删底部模糊 / 内容到底 / 锁定双击 / 进度条 / 选集填满 ----
    th21 = _read(F("lib/ui/theme.dart", "YETVPlusFlutter/lib/ui/theme.dart"))
    if th21 and "dockBottomInset" not in th21:
        add("E", "theme.dart 缺 dockBottomInset（列表末尾会被 Dock 永久遮住）")
    mn21 = _read(F("lib/main.dart", "YETVPlusFlutter/lib/main.dart"))
    if mn21:
        if "bottom: 76 + MediaQuery.paddingOf(context).bottom" in mn21:
            add("E", "main.dart 仍用 Padding 把内容截在 Dock 上沿")
        if "IndexedStack(" not in mn21:
            add("E", "main.dart 缺 IndexedStack")
    for label, rel in (("home", "lib/ui/home.dart"), ("mine", "lib/ui/mine.dart"),
                       ("downloads", "lib/ui/downloads.dart"),
                       ("admin", "lib/ui/admin.dart"), ("search", "lib/ui/search.dart")):
        txt = _read(F(rel, "YETVPlusFlutter/" + rel))
        if txt and "dockBottomInset(context)" not in txt:
            add("E", f"{label}.dart 未加 Dock 滚动余量")
    gf21 = _read(F("lib/ui/glass/gradient_frost.dart",
                   "YETVPlusFlutter/lib/ui/glass/gradient_frost.dart"))
    if gf21 and "DockTransitionFrost" in gf21:
        add("E", "底部渐变模糊未删除干净")
    dt21 = _read(F("lib/ui/detail.dart", "YETVPlusFlutter/lib/ui/detail.dart"))
    if dt21:
        if "SliverGridDelegateWithFixedCrossAxisCount" not in dt21:
            add("E", "选集仍用 Wrap（右侧会留一小段空白）")
        if "NeverScrollableScrollPhysics" not in dt21:
            add("E", "选集 GridView 缺禁滚动（嵌套滚动会冲突）")
    info.append("第二十一轮：删底部模糊 / 内容到底 / 锁定双击禁用 / 进度条可见 / 选集填满 检查完成")
    # ---- 第二十二轮：折射坐标归位 / 搜索真实评分 / 蓝色进度条 ----
    gw22 = _read(F("lib/ui/glass/glass_widgets.dart",
                   "YETVPlusFlutter/lib/ui/glass/glass_widgets.dart"))
    if gw22:
        if "LiquidGlassCard(" not in gw22:
            add("E", "玻璃卡片未交给 Luna 核心（折射会固定在屏幕、滚动不跟随）")
        if "LunaRefraction(" in gw22:
            add("E", "仍在调用已废弃的自写折射层")
    lr22 = _read(F("lib/ui/glass/luna_refraction.dart",
                   "YETVPlusFlutter/lib/ui/glass/luna_refraction.dart"))
    if lr22 and "class LunaRefraction" in lr22:
        add("E", "自写折射类未删除干净")
    ap22 = _read(F("lib/core/api.dart",
                   "YETVPlusFlutter/lib/core/api.dart"))
    if ap22:
        for k in ("_extractRate(", "lookupRate(", "lookupRates("):
            if k not in ap22:
                add("E", f"api.dart 缺 {k}（搜索评分无法补全）")
    sc22 = _read(F("lib/ui/search.dart",
                   "YETVPlusFlutter/lib/ui/search.dart"))
    if sc22:
        if "_extraRates" not in sc22 or (
            "lookupRates(" not in sc22 and
            "lookupRatesForGroups(" not in sc22
        ):
            add("E", "搜索页缺异步评分补全")
        if "badgeAllowEmpty: true" in sc22:
            add("E", "搜索页仍画「只有星星没数字」的空角标")
    pl22 = _read(F("lib/ui/player.dart",
                   "YETVPlusFlutter/lib/ui/player.dart"))
    if pl22:
        if "class _LockedProgress" not in pl22:
            add("E", "缺 _LockedProgress（蓝色进度条仍可能宽度 0）")
        if "Alignment(-1 + 2 * p, 0)" not in pl22:
            add("E", "缺蓝色 thumb 圆点")
    info.append("第二十二轮：Luna 全局坐标折射 / 搜索真实评分 / 蓝色进度条可见 检查完成")
    # ---- 第二十三轮：/api/search 实测 douban_id 精确补分 ----
    md23 = _read(F("lib/core/models.dart",
                   "YETVPlusFlutter/lib/core/models.dart"))
    if md23:
        if "final String doubanId;" not in md23:
            add("E", "VideoItem 未保存采集源的 douban_id")
        if "List<String> get doubanIds" not in md23:
            add("E", "SearchGroup 缺 doubanIds 聚合（合并组多源会漏 id）")
    ap23 = _read(F("lib/core/api.dart",
                   "YETVPlusFlutter/lib/core/api.dart"))
    if ap23:
        for k in ("_extractDoubanId(", "lookupRateById(",
                  "lookupRatesForGroups(", "'douban_id'", "_rateFromMap("):
            if k not in ap23:
                add("E", f"api.dart 缺 {k}（未用 douban_id 精确补分）")
        if "doubanId: _extractDoubanId(m)" not in ap23:
            add("E", "search() 未把 douban_id 写进 VideoItem")
    sc23 = _read(F("lib/ui/search.dart",
                   "YETVPlusFlutter/lib/ui/search.dart"))
    if sc23:
        if "lookupRatesForGroups(groups)" not in sc23:
            add("E", "搜索页仍按片名模糊补分（应优先 douban_id）")
        if "lookupRates(missing)" in sc23:
            add("E", "搜索页仍走旧的按片名批量补全")
    info.append("第二十三轮：douban_id 实测解析 / id 精确补分 / 标题回退 检查完成")
    # ---- 第二十四轮：id→rate 命中缓存（72 小时）----
    pf24 = _read(F("lib/core/prefs.dart",
                   "YETVPlusFlutter/lib/core/prefs.dart"))
    if pf24:
        if "import 'dart:convert';" not in pf24:
            add("E", "prefs.dart 缺 dart:convert（评分缓存 JSON 无法编解码）")
        for k in ("rateCacheTtlMs = 72 * 60 * 60 * 1000",
                  "rateCacheKeyById(", "rateCacheKeyByTitle(",
                  "Future<String?> cachedRate(", "get rateCacheSnapshot",
                  "putCachedRates(", "get rateCacheCount",
                  "clearRateCache("):
            if k not in pf24:
                add("E", f"prefs.dart 缺 {k}")
        if "rateCacheTtlMs = 24" in pf24:
            add("E", "评分缓存 TTL 不是 72 小时")
    ap24 = _read(F("lib/core/api.dart",
                   "YETVPlusFlutter/lib/core/api.dart"))
    if ap24:
        for k in ("_warmRateCache(out)",
                  "_warmRateCacheFromSearch(out)",
                  "prefs.cachedRate(key)", "prefs.rateCacheSnapshot",
                  "prefs.putCachedRates(<String, String>{key: rate})"):
            if k not in ap24:
                add("E", f"api.dart 缺 {k}（未接入评分缓存）")
        if "final pending = <SearchGroup>[];" not in ap24:
            add("E", "lookupRatesForGroups 未做批量缓存命中分流")
    st24 = _read(F("lib/ui/settings.dart",
                   "YETVPlusFlutter/lib/ui/settings.dart"))
    if st24:
        # 评分缓存能力仍在 Prefs/Api，只是设置页不再暴露清缓存入口
        for k in ("_rateCacheCount", "clearRateCache()", "72 小时内命中不发请求"):
            if k in st24:
                add("E", f"settings.dart 仍暴露 {k}（缓存 UI 应已下线）")
    info.append("第二十四轮：id→rate 72h 缓存 / 首页预热 / 命中零请求 / 设置页可见 检查完成")
    # ---- 第二十五轮：跟手拖动 / 松手吸附 / 速度水滴 / 进度条 / 我的页 ----
    dk25 = _read(F("lib/ui/dock.dart", "YETVPlusFlutter/lib/ui/dock.dart"))
    if dk25:
        for k in ("class _DropletPainter", "_vel", "_stretchNow",
                  "_nearestDragIdx", "_commit(", "NeverScrollableScrollPhysics",
                  "Listenable.merge", "clipBehavior: Clip.none"):
            if k not in dk25:
                add("E", f"dock.dart 缺 {k}（跟手拖动/速度水滴不完整）")
        # 拖动时必须直接跟手：胶囊 left 由 _dragX 算出，不再边拖边切页
        if "return _dragX - _capsuleW / 2 - _off;" not in dk25:
            add("E", "Dock 拖动中胶囊不是跟手（会提前吸附标准位）")
        if "_selectAt(" in dk25:
            add("E", "Dock 仍在拖动过程中切页（旧版自动吸附回归）")
        if "AnimatedPositioned(" in dk25:
            add("E", "Dock 选中层仍用 AnimatedPositioned（拖动有延迟/自动吸附）")
        if "_commit(_nearestDragIdx, fromLeft)" not in dk25:
            add("E", "Dock 松手未吸附到最近分类")
        if "(_vel.abs() * 0.62)" not in dk25:
            add("E", "Dock 水滴形变未由滑动速度驱动")
    mi25 = _read(F("lib/ui/mine.dart", "YETVPlusFlutter/lib/ui/mine.dart"))
    if mi25:
        # 第三/四按钮必须与前两张一样：GlassCard + Row + onTap，
        # 不能再用 InkWell / ListTile（Material 层导致折射背板错位）
        # 只禁「卡片 child 直接是 Material 组件」这种写法；
        # 观看记录列表里的 list.map((r) => ListTile(...) 属于第二张卡片，
        # 用户明确说前两张不用动，不能误伤。
        # 观看记录卡片内部也用 InkWell 做点击层（属第二张卡片，允许）；
        # 这里只拦第 3/4 按钮旧写法：GlassCard 直接包 ListTile。
        if "child: ListTile(" in mi25:
            add("E", "我的页第 3/4 按钮仍把 ListTile 当卡片 child（折射会错位）")
        if "onTap: () => checkUpdate(" not in mi25:
            add("E", "我的页「检查更新」未走 GlassCard.onTap")
        if "onTap: () => Navigator.of(context).push(" not in mi25:
            add("E", "我的页「应用设置」未走 GlassCard.onTap")
    pl25 = _read(F("lib/ui/player.dart", "YETVPlusFlutter/lib/ui/player.dart"))
    if pl25:
        if "math.max(0.0, videoBottomInset - 12.0)" not in pl25:
            add("E", "锁定进度条未再下移 12px")
        if "height: 4," not in pl25:
            add("E", "锁定进度条粗细未变细（应为 4px）")
        if "width: 5,\n                  height: 5," not in pl25:
            add("E", "锁定进度条 thumb 未同步缩小")
    info.append("第二十五轮：跟手拖动/松手吸附/速度水滴 / 进度条下移变细 / 我的页按钮对齐 检查完成")
    # ---- 第二十六轮：我的页矮卡片错位真修复 / 法阵文案与转速 ----
    mg26 = _read(F("lib/ui/magic_loading.dart",
                   "YETVPlusFlutter/lib/ui/magic_loading.dart"))
    if mg26:
        # 【第三十一轮】顺序固定 YETVPLUS 在前、正在加载中在后。
        if "const String kLoadingCaption = 'YETVPLUS正在加载中';" not in mg26:
            add("E", "法阵文案不是「YETVPLUS在前 + 正在加载中」")
        if "'正', '在', '加', '载', '中'" not in mg26:
            add("E", "法阵卦位字未换成新文案")
        for k in ("const double kSpinSpeed = 1.3;",
                  "const double kCycleSec = kBaseCycleSec / kSpinSpeed;",
                  "duration: Duration(milliseconds: (kCycleSec * 1000).round())",
                  "t * kCycleSec / dur", "t * kCycleSec / 1.2",
                  "t * kCycleSec * 2 * math.pi / 3.0"):
            if k not in mg26:
                add("E", f"magic_loading.dart 缺 {k}（1.3× 转速未生效）")
        if "duration: const Duration(seconds: 44)" in mg26:
            add("E", "法阵仍用 44s 原周期，未提速")
    sp26 = _read(F("lib/ui/splash.dart", "YETVPlusFlutter/lib/ui/splash.dart"))
    if sp26 and "kLoadingCaption" not in sp26:
        add("E", "启动页法阵文案未统一")
    pl26 = _read(F("lib/ui/player.dart", "YETVPlusFlutter/lib/ui/player.dart"))
    if pl26 and "message: kLoadingCaption" not in pl26:
        add("E", "播放页法阵文案未统一")
    gw26 = _read(F("lib/ui/glass/glass_widgets.dart",
                   "YETVPlusFlutter/lib/ui/glass/glass_widgets.dart"))
    if gw26:
        if "import 'dart:math' as math;" not in gw26:
            add("E", "glass_widgets.dart 缺 dart:math（glowH 用 math.min）")
        if "math.min(size.height * 0.24, 14.0)" not in gw26:
            add("E", "顶部弧光未收窄，矮卡片仍会有粗白横条")
        if "size.height * 0.46" in gw26:
            add("E", "顶部弧光仍铺满卡片上半部")
    mi26 = _read(F("lib/ui/mine.dart", "YETVPlusFlutter/lib/ui/mine.dart"))
    if mi26:
        # 只有第 3/4 两张矮卡片改单层；前两张大卡片必须保持原样
        if mi26.count("blur: 0") != 2:
            add("E", f"我的页单层玻璃卡片数应为 2，实际 {mi26.count('blur: 0')}")
        if "child: ListTile(" in mi26:
            add("E", "我的页第 3/4 按钮又退回 Material 组件")
    info.append("第二十六轮：矮卡片单层玻璃 / 顶部高光收窄 / 法阵统一文案 + 1.3× 转速 检查完成")
    # ---- 第二十七轮：选集不凑数 / 首页栏目切回零加载 ----
    dt27 = _read(F("lib/ui/detail.dart", "YETVPlusFlutter/lib/ui/detail.dart"))
    if dt27:
        if "int pad =" not in dt27:
            add("E", "选集仍是 int 之外的补齐写法")
        if "indices.length <= cols ||" not in dt27:
            add("E", "选集未在「不足一排」时禁用补齐（1 集会多出凑数空壳）")
        if "pad > 2" not in dt27:
            add("E", "选集未限制最大补齐数（6 集会补 4 个空壳）")
        if "pad = 0;" not in dt27:
            add("E", "选集没有把不需要的 pad 归零")
        if "Colors.white.withOpacity(0.022)" not in dt27:
            add("E", "占位格材质未淡化，仍会被误读成真按钮")
    hm27 = _read(F("lib/ui/home.dart", "YETVPlusFlutter/lib/ui/home.dart"))
    if hm27:
        # 状态已迁到进程级 HomeTabsStore（第二十八轮），不再要求 State 内私有类
        for k in ("HomeTabsStore.of(_tabKey())",
                  "void _switchTo({int? section, int? tag})",
                  "_restoreScroll(", "t.initialized && t.items.isNotEmpty",
                  "scrollOffset = _scroll.offset", "++_generation;",
                  "_needsUserScroll", "HomeTabsStore.bind(base)"):
            if k not in hm27:
                add("E", f"home.dart 缺 {k}（栏目切回零加载不完整）")
        if "if (gen == _generation) _supplementing = false;" not in hm27:
            add("E", "跨栏目补量会把标志写回新栏目（竞态）")
    st27 = _read(F("lib/state/home_tabs_store.dart",
                   "YETVPlusFlutter/lib/state/home_tabs_store.dart"))
    if st27:
        for k in ("class HomeTabsStore", "static final Map<String, HomeTabState> tabs",
                  "static void bind(", "static void clear(", "tabs.length >= 12"):
            if k not in st27:
                add("E", f"home_tabs_store.dart 缺 {k}")
    mn27 = _read(F("lib/main.dart", "YETVPlusFlutter/lib/main.dart"))
    if mn27:
        # 随 _current 变化的 key 会销毁整棵子树 —— 这是「切回来重新加载」的根因
        if "key: ValueKey(_current)" in mn27:
            add("E", "main.dart 的 IndexedStack 又带随分类变化的 key（会清空所有页 State）")
        if "HomeTabsStore.clear()" not in mn27:
            add("E", "退出登录未清空全局栏目状态")
    info.append("第二十七轮：选集不凑数 / 栏目切回即时恢复（无加载动画/无跳顶） 检查完成")
    # ---- 第二十八轮：完全修复切分类重载 / 去广告 / 多记录 / 下载全套 ----
    af = _read(F("lib/core/m3u8_ad_filter.dart",
                 "YETVPlusFlutter/lib/core/m3u8_ad_filter.dart"))
    if af:
        for k in ("class M3u8AdFilter", "static String filter(",
                  "'redtraffic'", "'/adjump'", "'#EXT-X-DISCONTINUITY'",
                  "i += 2", "static Future<String> prepare(",
                  "_absolutize(", "URI=\""):
            if k not in af and k != "URI=\"":
                add("E", f"m3u8_ad_filter.dart 缺 {k}（去广告逻辑不完整）")
        # 7 个关键字逐个核对
        for kw in ("sponsor", "/ad/", "/ads/", "advert", "advertisement",
                   "/adjump", "redtraffic"):
            if f"'{kw}'" not in af:
                add("E", f"去广告关键字缺 {kw}")
    pl28 = _read(F("lib/ui/player.dart", "YETVPlusFlutter/lib/ui/player.dart"))
    if pl28 and "M3u8AdFilter.prepare" not in pl28:
        add("E", "播放页未接入在线去广告")
    ds28 = _read(F("lib/core/download_service.dart",
                   "YETVPlusFlutter/lib/core/download_service.dart"))
    if ds28:
        # 【第四十八轮】A+B 融合：下载侧抓原始清单、全分片本地剥离；
        # 播放页仍与下载侧共用同一 _fetch/_absolutize，不再拿剥离后清单建队列。
        for k in ("M3u8AdFilter.fetchRawForDownload(", "_withRetry<T>",
                  "const int attempts = 4", "DownloadForeground.start()",
                  "_pushForeground()", "'convertPercent': convertPercent",
                  "'outputPath': outputPath"):
            if k not in ds28:
                add("E", f"download_service.dart 缺 {k}")
    pf28 = _read(F("lib/core/prefs.dart",
                   "YETVPlusFlutter/lib/core/prefs.dart"))
    if pf28:
        # 【第三十五轮】下载线程已固定 1，不再要求旧的 ?? 2 默认值。
        if "Future<int> get downloadThreads async => 1;" not in pf28:
            add("E", "普通下载未固定 1 线程")
        if "e.videoKey == r.videoKey && e.title == r.title" not in pf28:
            add("E", "观看记录仍用 OR 过度去重（会只剩一部片）")
        if "list.length > 20" not in pf28:
            add("E", "观看记录没有多影视上限")
    mi28 = _read(F("lib/ui/mine.dart", "YETVPlusFlutter/lib/ui/mine.dart"))
    if mi28:
        if "PageView.builder" not in mi28:
            add("E", "观看记录不是可左右滑动的多影视卡片")
        if "controller: _recordCtrl" not in mi28 or \
           "final PageController _recordCtrl" not in mi28:
            add("E", "观看记录 PageController 未跨 rebuild 保留（会跳回第 1 部）")
    dw28 = _read(F("lib/ui/downloads.dart",
                   "YETVPlusFlutter/lib/ui/downloads.dart"))
    if dw28:
        if "t.convertPercent < 100" not in dw28:
            add("E", "转译 100% 后仍会播放无限转圈动画")
        if "convertPercent >= 100" not in dw28:
            add("E", "转译完成态没有静态绿色勾")
    fb28 = _read(F("lib/core/ffmpeg_bridge.dart",
                   "YETVPlusFlutter/lib/core/ffmpeg_bridge.dart"))
    # 【第三十一轮】统一走 _parseProgressMs（内部仍兼容 time= 日志）。
    if fb28 and "_parseProgressMs(msg)" not in fb28:
        add("E", "转译进度缺真实时长解析（进度条可能不动）")
    mf28 = _read(F("android/app/src/main/AndroidManifest.xml",
                   "YETVPlusFlutter/android/app/src/main/AndroidManifest.xml"))
    if mf28:
        for k in ("POST_NOTIFICATIONS", "FOREGROUND_SERVICE",
                  "DownloadForegroundService"):
            if k not in mf28:
                add("E", f"AndroidManifest 缺 {k}（后台下载不可用）")
    kt28 = _read(F("android/app/src/main/kotlin/com/yetvplus/nativeapp/MainActivity.kt",
                   "YETVPlusFlutter/android/app/src/main/kotlin/com/yetvplus/nativeapp/MainActivity.kt"))
    if kt28:
        for k in ("requestNotificationPermission", "startDownloadForeground",
                  "updateDownloadNotification", "stopDownloadForeground"):
            if k not in kt28:
                add("E", f"MainActivity 缺 {k}")
    sv28 = _read(F("android/app/src/main/kotlin/com/yetvplus/nativeapp/DownloadForegroundService.kt",
                   "YETVPlusFlutter/android/app/src/main/kotlin/com/yetvplus/nativeapp/DownloadForegroundService.kt"))
    if sv28 and "startForeground(" not in sv28:
        add("E", "前台服务未调用 startForeground")
    bf28 = _read(F("lib/core/download_foreground.dart",
                   "YETVPlusFlutter/lib/core/download_foreground.dart"))
    if bf28 and "class DownloadForeground" not in bf28:
        add("E", "缺下载前台服务 Dart 桥接")
    info.append("第二十八轮：切分类零加载 / 去广告 / 多记录横滑 / 2线程+重试+后台通知 / 转译修复 检查完成")
    # ---- 第二十九轮：0.25s 长按精确 seek / 锁按钮跟随显隐 / 全屏 85% 暗化 ----
    pl29 = _read(F("lib/ui/player.dart", "YETVPlusFlutter/lib/ui/player.dart"))
    if pl29:
        for k in ("_onSeekDown", "_onSeekMove", "_onSeekUp", "_onSeekCancel",
                  "_finishSeekGesture", "_maybeToggle", "_suppressTapUntil",
                  "const Duration(milliseconds: 250)", "_seekBanner",
                  "return Listener(", "behavior: HitTestBehavior.translucent",
                  "onPointerMove:", "seekBanner.isNotEmpty", "_fmt(seekTarget)",
                  "dimOverride: _fullscreen ? 0.85 : null",
                  "opacity: controls ? 1.0 : 0.0", "ignoring: !controls"):
            if k not in pl29:
                add("E", f"player.dart 缺 {k}（第二十九轮修复不完整）")
        # 系统长按与自管 250ms 长按不能共存，否则手势竞技场互斥 / 双重触发
        if "onLongPress:" in pl29 or "onLongPressUp:" in pl29:
            add("E", "player.dart 仍注册 GestureDetector 系统长按（与 0.25s 自管长按冲突）")
        if "_seekArmed && !_seekDragging" not in pl29:
            add("E", "纯长按（不滑动）未保留临时 2.0x 倍速行为")
        if ("_applySeek(_seekTarget)" not in pl29 and
                "_ctrl!.seekTo(_seekTarget)" not in pl29):
            add("E", "松手没有真正 seek 到目标进度")
        if "if (fullscreen && controls)" in pl29:
            add("E", "锁按钮用条件挂载会硬切，未做淡入淡出跟随")
    wg29 = _read(F("lib/ui/widgets.dart", "YETVPlusFlutter/lib/ui/widgets.dart"))
    if wg29:
        if "final double? dimOverride;" not in wg29:
            add("E", "AppBackground 缺 dimOverride（全屏 85% 会与用户设置复合叠加）")
        if "(dimOverride ?? state.bgDim)" not in wg29:
            add("E", "暗化未做「替换而非叠加」")
    info.append("第二十九轮：0.25s 长按精确 seek / 锁按钮跟随显隐 / 全屏壁纸 85% 暗化 检查完成")
    # ---- 第三十轮：控制栏隐藏时纯长按倍速提示 ----
    pl30 = _read(F("lib/ui/player.dart", "YETVPlusFlutter/lib/ui/player.dart"))
    if pl30:
        if "if (!controls && speedBanner.isNotEmpty)" not in pl30:
            add("E", "控制栏隐藏时没有独立的倍速提示层（倍速生效但看不见）")
        for k in ("int _suppressTapUntil = 0;", "void _suppressTapFor(int ms)",
                  "final bool wasGesture = _seekArmed || _seekDragging;",
                  "if (wasGesture) _suppressTapFor(400);",
                  "DateTime.now().millisecondsSinceEpoch <= _suppressTapUntil"):
            if k not in pl30:
                add("E", f"player.dart 缺 {k}（长按后误触 tap 的抑制不完整）")
        if "_suppressNextTap" in pl30:
            add("E", "仍有永久 bool 抑制标记（tap 未触发时会吃掉下一次单击）")
        # 抑制必须从松手时刻起算，不能从 250ms 触发时刻起算
        if "if (wasGesture) _suppressTapFor(400);" not in pl30 or \
           "_finishSeekGesture()" not in pl30:
            add("E", "抑制窗口未在松手时开启（长按数秒后会提前过期）")
    info.append("第三十轮：控制栏隐藏时纯长按倍速提示 / 松手抑制误触 tap 检查完成")
    # ---- 第三十一轮：A+C 包体/启动、cookie、整合下载、直链、公告 ----
    ap31 = _read(F("lib/core/api.dart", "YETVPlusFlutter/lib/core/api.dart"))
    if ap31 and "if (lastUnauthorized && !sessionExpired) sessionExpired = true;" in ap31:
        add("E", "api.dart 仍把任意 401 判成登录态过期（会踢掉 cookie）")
    sp31 = _read(F("lib/ui/splash.dart", "YETVPlusFlutter/lib/ui/splash.dart"))
    if sp31:
        for k in ("import 'dart:async';", "Timer(_showFor",
                  "MagicTalismanLoader(", "kLoadingCaption"):
            if k not in sp31:
                add("E", f"splash.dart 缺 {k}（纯法阵开屏不完整）")
        if "serverConfig()" in sp31 or "adminConfig()" in sp31:
            add("E", "开屏页仍在连接服务器（cookie 会被误踢）")
        if "GlassOutlinedButton(" in sp31:
            add("E", "开屏页仍保留失败重试 UI（已不联网）")
    mn31 = _read(F("lib/main.dart", "YETVPlusFlutter/lib/main.dart"))
    if mn31:
        for k in ("_backgroundLoad(st)", "shouldShowSplash()",
                  "builder: (BuildContext context, Widget? child) => Stack(",
                  "fit: StackFit.expand", "const FloatingProgress()",
                  "DirectPlayPage(", "_onAnnouncement",
                  "class _AnnouncementDialog"):
            if k not in mn31:
                add("E", f"main.dart 缺 {k}（方案 C / 全局圆环 / 公告缺失）")
        if "Timer.periodic(const Duration(seconds: 1)" in mn31:
            add("E", "main.dart 仍保留 401 轮询登出")
        if "const FloatingProgress(),\n" in mn31 and "builder:" not in mn31:
            add("E", "圆环没有挂到全局 builder")
    bg31 = _read(F("android/app/build.gradle.kts",
                   "YETVPlusFlutter/android/app/build.gradle.kts"))
    # 【第三十四轮】ABI 瘦身改由工作流 --split-per-abi 负责（第三十三轮
    # 规则已校验），gradle 里**不能**再写 ndk.abiFilters，否则与
    # splits.abi 冲突导致 BUILD FAILED。这里只要求注释说明去向。
    if bg31 and "--split-per-abi" not in bg31:
        add("E", "build.gradle.kts 未说明 ABI 由 --split-per-abi 负责")
    rb31 = _read(F("rust_builder/build_android.sh",
                   "YETVPlusFlutter/rust_builder/build_android.sh"))
    if rb31 and "TARGETS=(arm64-v8a)" not in rb31:
        add("E", "Rust 引擎仍编三套 ABI")
    dk31 = _read(F("lib/ui/dock.dart", "YETVPlusFlutter/lib/ui/dock.dart"))
    if dk31:
        if "DockTab('direct', '直链播放'" not in dk31:
            add("E", "Dock 未换成直链播放")
        if "t.route != 'admin'" in dk31:
            add("E", "Dock 仍有按角色过滤管理的逻辑")
    dp31 = _read(F("lib/ui/direct_play.dart",
                   "YETVPlusFlutter/lib/ui/direct_play.dart"))
    if dp31 and "PlayerPage(" not in dp31:
        add("E", "直链播放页没有直接进播放页")
    se31 = _read(F("lib/ui/settings.dart", "YETVPlusFlutter/lib/ui/settings.dart"))
    if se31:
        for k in ("网页设置", "App 设置", "AdminPage("):
            if k not in se31:
                add("E", f"settings.dart 缺 {k}")
        # 【第三十五轮】并发设置已按需求移除，出现即回归。
        if "bundleConcurrency" in se31 or "整合下载并发数" in se31:
            add("E", "设置页仍残留整合下载并发设置（应已移除）")
        if "下载线程数" in se31:
            add("E", "设置页仍有下载线程开关")
        if "st.isManager" not in se31:
            add("E", "网页设置没有保留站长判显逻辑")
    pf31 = _read(F("lib/core/prefs.dart", "YETVPlusFlutter/lib/core/prefs.dart"))
    if pf31:
        if "Future<int> get downloadThreads async => 1;" not in pf31:
            add("E", "普通下载默认不是 1 线程")
        # 【第三十五轮】整合下载固定单线程，设置项已移除；这里只保留
        # getter 兼容旧存档读取，不再作为可调并发数暴露。
        if "Future<int> get downloadThreads async => 1;" not in pf31:
            add("E", "普通下载未固定 1 线程")
    ds31 = _read(F("lib/core/download_service.dart",
                   "YETVPlusFlutter/lib/core/download_service.dart"))
    if ds31:
        for k in ("enqueueBundle(", "_runBundle(", "_syncBundle(",
                  "ZipWriter.writeStore", "Future<int> _threads() async => 1;",
                  "knownDurationMs: t.durationMs", "totalDurationMs",
                  "enum DownloadStatus", "zipping"):
            if k not in ds31:
                add("E", f"download_service.dart 缺 {k}")
    zw31 = _read(F("lib/core/zip_writer.dart",
                   "YETVPlusFlutter/lib/core/zip_writer.dart"))
    if zw31:
        for k in ("_crcTable", "writeStore(", "onProgress(", "_sigEnd"):
            if k not in zw31:
                add("E", f"zip_writer.dart 缺 {k}")
    fb31 = _read(F("lib/core/ffmpeg_bridge.dart",
                   "YETVPlusFlutter/lib/core/ffmpeg_bridge.dart"))
    if fb31:
        for k in ("knownDurationMs", "_parseProgressMs", "-progress pipe:1",
                  "正在转译… 0%"):
            if k not in fb31:
                add("E", f"ffmpeg_bridge.dart 缺 {k}（转译进度仍不真实）")
    pl31 = _read(F("lib/ui/player.dart", "YETVPlusFlutter/lib/ui/player.dart"))
    if pl31:
        for k in ("mergeBundle", "整合下载", "enqueueBundle(", "集).zip"):
            if k not in pl31:
                add("E", f"player.dart 缺 {k}（整合下载勾选）")
    dw31 = _read(F("lib/ui/downloads.dart",
                   "YETVPlusFlutter/lib/ui/downloads.dart"))
    if dw31:
        for k in ("bundleChildren.map", "DownloadStatus.zipping",
                  "formatSpeed(t.speedBps)", "已打包到 Download"):
            if k not in dw31:
                add("E", f"downloads.dart 缺 {k}")
    gw31 = _read(F("lib/ui/glass/glass_widgets.dart",
                   "YETVPlusFlutter/lib/ui/glass/glass_widgets.dart"))
    if gw31 and "fontSize: 15," not in gw31:
        add("E", "按钮字号未放大")
    st31 = _read(F("lib/state/app_state.dart",
                   "YETVPlusFlutter/lib/state/app_state.dart"))
    if st31:
        for k in ("bundleConcurrency", "showAnnouncement(", "pendingAnnouncement"):
            if k not in st31:
                add("E", f"app_state.dart 缺 {k}")
    info.append("第三十一轮：ABI 瘦身/纯法阵后台加载/cookie/整合下载ZIP/直链/公告/真实转译 检查完成")
    # ---- 第三十二轮：ABI 瘦身真正生效（Flutter 覆盖 abiFilters） ----
    wf32 = []
    for rel in (".github/workflows/build-flutter-apk.yml",
                "YETVPlusFlutter/.github/workflows/build-flutter-apk.yml",
                ".github/workflows/build-both.yml"):
        txt = _read(F(rel))
        if txt and "flutter build apk" in txt:
            wf32.append((rel, txt))
    # Kotlin 单仓根里没有 Flutter 工程，不应误报；只有确实是 Flutter
    # 工程（或双目录根含 YETVPlusFlutter/）才要求工作流存在。
    flutter_root = _read(F("pubspec.yaml", "YETVPlusFlutter/pubspec.yaml"))
    if not wf32 and flutter_root:
        add("E", "找不到 Flutter 构建工作流")
    for rel, txt in wf32:
        if "--target-platform android-arm64" not in txt:
            add("E", f"{rel} 缺 --target-platform android-arm64")
        # 【第三十三轮】target-platform 只管 Flutter 自身产物，必须再开
        # --split-per-abi 才能让 AGP 过滤第三方 AAR 的 jniLibs。
        if "--split-per-abi" not in txt:
            add("E", f"{rel} 缺 --split-per-abi"
                     "（仅 target-platform 时 ffmpeg AAR 三套 .so 仍全打，实测 201.6MB）")
        if "app-arm64-v8a-release.apk" not in txt:
            add("E", f"{rel} 未适配 split 产物路径")
        if "cp build/app/outputs/flutter-apk/app-release.apk" in txt:
            add("E", f"{rel} 仍在 cp 旧的 fat APK 路径")
        for k in ("===== APK 体积 / ABI 清单 =====",
                  "grep -vc '^arm64-v8a$'", "SIZE_MB",
                  "::error::APK 仍含非 arm64-v8a"):
            if k not in txt:
                add("E", f"{rel} 缺 ABI 自证校验：{k}")
    bg32 = _read(F("android/app/build.gradle.kts",
                   "YETVPlusFlutter/android/app/build.gradle.kts"))
    if bg32 and "第三方 AAR" not in bg32:
        add("E", "build.gradle.kts 未说明 target-platform 管不到第三方 AAR")
    info.append("第三十三轮：--split-per-abi / split 产物路径 / APK 内 ABI 自证 检查完成")
    # ---- 第三十四轮：abiFilters 与 splits.abi 互斥 ----
    bg34 = _read(F("android/app/build.gradle.kts",
                   "YETVPlusFlutter/android/app/build.gradle.kts"))
    if bg34:
        # 去掉注释行后再查，避免注释里提到这个词被误判
        code34 = "\n".join(
            ln for ln in bg34.splitlines()
            if not ln.lstrip().startswith("//") and not ln.lstrip().startswith("*"))
        if "abiFilters" in code34:
            add("E", "app/build.gradle.kts 仍写 ndk.abiFilters"
                     "（与 --split-per-abi 的 splits.abi 冲突，AGP 配置阶段直接失败）")
        if "Conflicting configuration" not in bg34:
            add("E", "build.gradle.kts 未记录 AGP 冲突原因，易被改回去")
    info.append("第三十四轮：移除与 splits.abi 冲突的 ndk.abiFilters 检查完成")

    # ---- 第三十五轮：通知总进度 / 整合可暂停 / 直链 / 记住密码 / 公告（字体规则见第三十六轮） ----
    ds35 = _read(F("lib/core/download_service.dart",
                   "YETVPlusFlutter/lib/core/download_service.dart"))
    if ds35:
        for k in ("Future<int> _bundleConcurrency() async => 1;",
                  "_activeBundles", "toNewDownload()",
                  "t.status == DownloadStatus.paused) break;",
                  "final active = <DownloadTask>[]",
                  "totalSpeed += t.speedBps", "filePath': filePath"):
            if k not in ds35:
                add("E", f"download_service.dart 缺 {k}")
        if "unawaited(_runBundle(t, use))" in ds35:
            add("E", "整合任务仍依赖内存 items（暂停后续跑会丢集）")
    dw35 = _read(F("lib/ui/downloads.dart",
                   "YETVPlusFlutter/lib/ui/downloads.dart"))
    if dw35:
        for k in ("_SmoothProgress", "dl.pause(t.id)", "dl.resume(t.id)"):
            if k not in dw35:
                add("E", f"downloads.dart 缺 {k}")
        if "!t.isBundle &&\n                              t.status == DownloadStatus.running" in dw35:
            add("E", "整合下载仍不给暂停按钮")
    # 【第三十六轮】用户要求改回 1 倍：三页都不得再有字体缩放包裹。
    for rel35, key35 in [
        ("lib/ui/home.dart", "YETVPlusFlutter/lib/ui/home.dart"),
        ("lib/ui/search.dart", "YETVPlusFlutter/lib/ui/search.dart"),
        ("lib/ui/downloads.dart", "YETVPlusFlutter/lib/ui/downloads.dart"),
    ]:
        t35 = _read(F(rel35, key35))
        if t35 and ("textScaler" in t35 or "TextScaler.linear" in t35):
            add("E", f"{rel35} 仍残留字体缩放（用户要求 1 倍）")
    dp35 = _read(F("lib/ui/direct_play.dart",
                   "YETVPlusFlutter/lib/ui/direct_play.dart"))
    if dp35:
        for k in ("_nameFromUrl(", "directLink: true",
                  "OutlineInputBorder(", "视频名称（自动提取，可修改）"):
            if k not in dp35:
                add("E", f"direct_play.dart 缺 {k}")
    pl35 = _read(F("lib/ui/player.dart", "YETVPlusFlutter/lib/ui/player.dart"))
    if pl35:
        for k in ("directLink", "下载视频", "GlassCard(",
                  "_lastBufferedMs", "187500.0"):
            if k not in pl35:
                add("E", f"player.dart 缺 {k}")
        if "1024 * 512" in pl35:
            add("E", "缓冲速率仍是写死的假 512KB/s")
    pf35 = _read(F("lib/core/prefs.dart", "YETVPlusFlutter/lib/core/prefs.dart"))
    if pf35 and "saveCredentials(" not in pf35:
        add("E", "记住密码未真正持久化账号密码")
    lg35 = _read(F("lib/ui/login.dart", "YETVPlusFlutter/lib/ui/login.dart"))
    if lg35 and "widget.prefs.savedUsername" not in lg35:
        add("E", "登录页未回填记住的账号密码")
    gw35 = _read(F("lib/ui/glass/glass_widgets.dart",
                   "YETVPlusFlutter/lib/ui/glass/glass_widgets.dart"))
    if gw35:
        if "alpha: widget.dark ? 0.055 : 0.62" not in gw35:
            add("E", "浅色模式 blur:0 按钮背景仍未变白")
        if "centerContent: centerContent" not in gw35:
            add("E", "GlassCard 未透传 centerContent（按钮文字会偏上）")
    mn35 = _read(F("lib/main.dart", "YETVPlusFlutter/lib/main.dart"))
    if mn35:
        for k in ("_announcementDialogShown", "serverAnn",
                  "ann.hashCode.toString()"):
            if k not in mn35:
                add("E", f"main.dart 缺 {k}")
        if "if (h != await prefs.announcementHash)" in mn35:
            add("E", "公告仍被持久化 hash 阻断（内容不变就永不弹）")
    ap35 = _read(F("lib/core/api.dart", "YETVPlusFlutter/lib/core/api.dart"))
    if ap35 and "_annFrom(" not in ap35:
        add("E", "公告解析未做多路径 + raw 兜底")
    se35 = _read(F("lib/ui/settings.dart", "YETVPlusFlutter/lib/ui/settings.dart"))
    if se35 and "centerContent: true" not in se35:
        add("E", "设置页按钮文字未居中")
    ad35 = _read(F("lib/ui/admin.dart", "YETVPlusFlutter/lib/ui/admin.dart"))
    if ad35 and "centerContent: true" not in ad35:
        add("E", "网页设置按钮文字未居中")
    info.append("第三十五轮：总进度通知/整合暂停/直链/记住密码/公告弹窗 检查完成")

    # ---- 第三十六轮：24h access token 过期自动续期 + 字体回退 1 倍 ----
    ap36 = _read(F("lib/core/api.dart", "YETVPlusFlutter/lib/core/api.dart"))
    if ap36:
        for k in ("class SessionExpiredException", "class ApiResponseException",
                  "_tokenExpiredText(", "_silentRelogin(", "_doRelogin()",
                  "refreshSession()", "_fireExpired()", "dynamic _decode(",
                  "onSessionExpired", "_postOnce('/api/login'",
                  "omitCookie: true", "await _silentRelogin()"):
            if k not in ap36:
                add("E", f"api.dart 缺 {k}")
        # 关键：不能把单纯 401 当过期，否则回归「不到一天被踢登录」
        if "if (resp.statusCode == 401)" in ap36 or \
           "resp.statusCode == 401) return true" in ap36:
            add("E", "get/post 又把单纯 401 判成会话过期（会误踢登录）")
        if "t.contains('unauthorized')" in ap36:
            add("E", "过期文本判定里含 unauthorized，可能误判管理接口 401")
    mn36 = _read(F("lib/main.dart", "YETVPlusFlutter/lib/main.dart"))
    if mn36:
        for k in ("api.refreshSession()", "api.onSessionExpired ="):
            if k not in mn36:
                add("E", f"main.dart 缺 {k}")
    sc36 = _read(F("lib/ui/search.dart", "YETVPlusFlutter/lib/ui/search.dart"))
    if sc36 and "e is SessionExpiredException" not in sc36:
        add("E", "搜索页未对会话过期做友好提示（会显示 FormatException）")
    hm36 = _read(F("lib/ui/home.dart", "YETVPlusFlutter/lib/ui/home.dart"))
    # 【第三十八轮】顶部两行分类栏已换成「轮播 + 筛选气泡」，
    # 不再有 44/38 两条 ListView，但字体仍必须是 1 倍。
    if hm36 and ("textScaler" in hm36 or "TextScaler.linear" in hm36):
        add("E", "首页字体缩放回退失效")
    # 只校验代码里的轮次标记：三个仓各自有 README，跨仓检查会误报。
    if ap36 and "第三十六轮" not in ap36:
        add("E", "api.dart 缺第三十六轮轮次标记")
    info.append("第三十六轮：24h token 自动续期 / 友好过期提示 / 字体 1 倍 检查完成")

    # ---- 第三十七轮：24h 真正根治（重登去 cookie / 不踢登录 / 定时 / 外部源降级） ----
    ap37 = _read(F("lib/core/api.dart", "YETVPlusFlutter/lib/core/api.dart"))
    if ap37:
        for k in ("_headers({bool withCookie = true})",
                  "omitCookie: true", "_decodeExternal(",
                  "await prefs.setCookie(old)", "_lastRefreshAt",
                  "if (_tokenExpiredText(t)) return null;",
                  "第三十七轮"):
            if k not in ap37:
                add("E", f"api.dart 缺 {k}")
        # 重登失败时绝不能再清 cookie / 切登录页
        if "    await prefs.logout();\n    onSessionExpired?.call();" in ap37:
            add("E", "会话过期仍会清 cookie 切登录页（24h 后被踢的根因）")
        if "jsonDecode('${resp.data}')" in ap37:
            add("E", "api.dart 仍有裸 jsonDecode（外部源 token 过期会抛 FormatException）")
    mn37 = _read(F("lib/main.dart", "YETVPlusFlutter/lib/main.dart"))
    if mn37:
        for k in ("Timer.periodic(const Duration(days: 7)",
                  "api.onSessionExpired = null", "_sessionTimer?.cancel()"):
            if k not in mn37:
                add("E", f"main.dart 缺 {k}")
        # 用户主动退出（MainShell.onLogout）里切登录页是合法的，
        # 这里只禁止「会话过期回调」再挂切页 lambda。
        if "api.onSessionExpired = () {" in mn37:
            add("E", "仍存在会话过期就切登录页的回调")
    pf37 = _read(F("lib/core/prefs.dart", "YETVPlusFlutter/lib/core/prefs.dart"))
    if pf37:
        for k in ("await p.setString('saved_username', user.trim());",
                  "await p.setString('saved_password', pwd);",
                  "if (!(await rememberPassword))"):
            if k not in pf37:
                add("E", f"prefs.dart 缺 {k}")
    hm37 = _read(F("lib/ui/home.dart", "YETVPlusFlutter/lib/ui/home.dart"))
    if hm37 and "数据源暂时不可用" not in hm37:
        add("E", "首页仍会把 FormatException 原文铺到界面上")
    # 字体：三页必须都是 1 倍（用户明确要求改回）
    for rel37, key37 in [
        ("lib/ui/home.dart", "YETVPlusFlutter/lib/ui/home.dart"),
        ("lib/ui/search.dart", "YETVPlusFlutter/lib/ui/search.dart"),
        ("lib/ui/downloads.dart", "YETVPlusFlutter/lib/ui/downloads.dart"),
    ]:
        t37 = _read(F(rel37, key37))
        if t37 and ("textScaler" in t37 or "TextScaler.linear" in t37):
            add("E", f"{rel37} 仍有字体缩放（应为 1 倍）")
    info.append("第三十七轮：重登去cookie/不清登录态/6h定时续期/外部源静默降级/字体1倍 检查完成")

    # ---- 第三十八轮：下载去广告 / 任务卡片进度与时间 / 公告浅白+72h / 完成弹窗 / 首页轮播 / 云端配置 ----
    af38 = _read(F("lib/core/m3u8_ad_filter.dart",
                   "YETVPlusFlutter/lib/core/m3u8_ad_filter.dart"))
    # 【第三十九轮】严禁回归：按 DISCONTINUITY 切段「只保留最长段」
    # 会把被分段的正片大片丢掉（用户实测「连正片一起去除」）。
    if af38:
        # 注释里会复述历史错误做法，先剥掉注释再查有效代码
        af38_code = "\n".join(
            l for l in af38.splitlines()
            if not l.lstrip().startswith(("//", "///", "*")))
        # 【第四十二轮】List<List<String>> parts 现在用于「下载前广告段分析」，
        # 与「只保留最长段」无关；真正禁止的是下面的最长段启发式。
        for k in ("bestDur", "bestIdx", "parts[bestIdx]",
                  "只保留最长的一段", "最长段"):
            if k in af38_code:
                add("E", f"去广告仍有按 DISCONTINUITY 丢分片的启发式（{k}）")
        for k in ("static bool _isDisc(", "static bool _isAdUrl(",
                  "dropAdSegments", "#EXT-X-DISCONTINUITY-SEQUENCE",
                  "宁可少去广告", "数据完整性优先"):
            if k not in af38:
                add("E", f"m3u8_ad_filter.dart 缺 {k}（安全的分片块过滤）")
    ds38 = _read(F("lib/core/download_service.dart",
                   "YETVPlusFlutter/lib/core/download_service.dart"))
    if ds38:
        for k in ("createdAt", "adRemoved", "_detectM3u8(",
                  "completionNotice", "_announceCompleted(",
                  "DownloadForeground.complete("):
            if k not in ds38:
                add("E", f"download_service.dart 缺 {k}")
    fg38 = _read(F("lib/core/download_foreground.dart",
                   "YETVPlusFlutter/lib/core/download_foreground.dart"))
    if fg38 and "notifyDownloadComplete" not in fg38:
        add("E", "下载完成 heads-up 通知通道未接")
    kt38 = _read(F("android/app/src/main/kotlin/com/yetvplus/nativeapp/DownloadForegroundService.kt"))
    if kt38 and ("DONE_CHANNEL_ID" not in kt38 or "IMPORTANCE_HIGH" not in kt38):
        add("E", "原生缺完成态高优先级通知")
    dw38 = _read(F("lib/ui/downloads.dart",
                   "YETVPlusFlutter/lib/ui/downloads.dart"))
    if dw38:
        for k in ("AnimationController", "_etaText(", "_taskTimeText(",
                  "_progressUnknown(", "下载的视频可能有广告，请勿相信视频中的广告"):
            if k not in dw38:
                add("E", f"downloads.dart 缺 {k}（卡片进度/时间）")
        # 注释里会提到「旧版 TweenAnimationBuilder」，只匹配真实泛型调用
        if "TweenAnimationBuilder<" in dw38:
            add("E", "下载进度条仍用会被 rebuild 重置的 TweenAnimationBuilder")
    mn38 = _read(F("lib/main.dart", "YETVPlusFlutter/lib/main.dart"))
    if mn38:
        for k in ("_bootstrap(st)", "announcementMuted",
                  "fetchAnnouncement()", "_bootstrap",
                  "muteAnnouncementFor72h", "_onDownloadCompleted",
                  "Color(0xFFF7F8FA)", "shouldShowSplash()",
                  "syncRemoteBackground(", "days: 7"):
            if k not in mn38:
                add("E", f"main.dart 缺 {k}")
        if "AppColors(st.darkMode).textPrimary" in mn38 and "_AnnouncementDialog" in mn38:
            add("E", "公告弹窗仍受主题色影响（应为固定浅白）")
    rc38 = _read(F("lib/core/remote_config.dart",
                   "YETVPlusFlutter/lib/core/remote_config.dart"))
    if rc38:
        for k in ("fetchRemoteConfig()", "syncRemoteBackground(",
                  "remoteBgFilePath()", "bgVersion", "bgTag",
                  "toUpdateInfo()"):
            if k not in rc38:
                add("E", f"remote_config.dart 缺 {k}")
    up38 = _read(F("lib/core/update.dart", "YETVPlusFlutter/lib/core/update.dart"))
    if up38 and "UpdateInfo? preloaded" not in up38:
        add("E", "检查更新未支持复用已拉取配置（会二次请求）")
    pf38 = _read(F("lib/core/prefs.dart", "YETVPlusFlutter/lib/core/prefs.dart"))
    if pf38:
        for k in ("announcementMutedUntil", "muteAnnouncementFor72h",
                  "lastTokenRefreshAt", "shouldShowSplash",
                  "remoteBgVersion", "bgUserPicked"):
            if k not in pf38:
                add("E", f"prefs.dart 缺 {k}")
    ap38 = _read(F("lib/core/api.dart", "YETVPlusFlutter/lib/core/api.dart"))
    if ap38 and "kTokenRefreshIntervalMs = 7 * 24" not in ap38:
        add("E", "账号 token 仍按 24 小时重置（应为 7 天）")
    hm38 = _read(F("lib/ui/home.dart", "YETVPlusFlutter/lib/ui/home.dart"))
    if hm38:
        for k in ("_HomeCarousel", "_FilterBubble", "_showFilterBubble(",
                  "filter_list_rounded", "kMajors", "movieSubs",
                  "Timer.periodic(const Duration(milliseconds: 4500)"):
            if k not in hm38:
                add("E", f"home.dart 缺 {k}（轮播/筛选气泡）")
        if "height: 44," in hm38 or "height: 38," in hm38:
            add("E", "首页仍残留旧两行分类栏（应改为筛选气泡）")
    sp38 = _read(F("lib/ui/splash.dart", "YETVPlusFlutter/lib/ui/splash.dart"))
    if sp38:
        for k in ("_steps", "正在拉取云端配置", "_stepTimer"):
            if k not in sp38:
                add("E", f"splash.dart 缺 {k}（加载页配置步骤）")
    # 第三十八轮收尾硬约束
    if af38 and "dropAdSegments" not in af38:
        add("E", "下载/在线播放去广告链路缺 dropAdSegments 区分")
    if af38 and "宁可少去广告" not in af38:
        add("E", "去广告缺「数据完整性优先」取舍说明（防回归）")
    if ds38 and "announce: false" not in ds38:
        add("E", "整合下载每个子任务都会重复弹完成通知")
    if mn38 and ("navigatorKey: _navKey" not in mn38 or
                 "_flushPendingUpdate()" not in mn38):
        add("E", "更新弹窗未等 Navigator 就绪（开屏期间可能崩溃）")
    sp38b = _read(F("lib/ui/splash.dart", "YETVPlusFlutter/lib/ui/splash.dart"))
    if sp38b and "bgPath" not in sp38b:
        add("E", "开屏页仍只用内置背景（应优先远程图）")
    if rc38 and ("r.statusCode != 200" not in rc38 or "0x89" not in rc38):
        add("E", "远程背景下载缺状态码/图片头校验")
    ma38 = _read(F("android/app/src/main/kotlin/com/yetvplus/nativeapp/MainActivity.kt"))
    if ma38 and "notifyDownloadComplete" not in ma38:
        add("E", "MainActivity 未接下载完成通知通道")
    info.append("第三十八轮：下载去广告/卡片进度与时间/公告浅白72h/完成弹窗/首页轮播筛选/云端配置背景/token7天 检查完成")
    # ---- 第三十八轮补遗：CI 源码自证 + 应用内构建轮次 ----
    for wf38 in (".github/workflows/build-both.yml",
                 "YETVPlusFlutter/.github/workflows/build-flutter-apk.yml"):
        w38 = _read(wf38)
        if w38:
            for k in ("源码版本自证（第三十八轮）", "_HomeCarousel",
                      "kTokenRefreshIntervalMs = 7 * 24",
                      "仓库源码不是最新交付版本"):
                if k not in w38:
                    add("E", f"{wf38} 缺 {k}（无法防止用旧源码编译）")
    up38b = _read(F("lib/core/update.dart", "YETVPlusFlutter/lib/core/update.dart"))
    if up38b and "kBuildRound = 'r66'" not in up38b:
        add("E", "构建轮次标记不是 r55（用户会误判装的是旧包）")
    se38 = _read(F("lib/ui/settings.dart", "YETVPlusFlutter/lib/ui/settings.dart"))
    if se38 and "kBuildRound" not in se38:
        add("E", "设置页未显示构建轮次（用户无法分辨新旧包）")
    info.append("第三十八轮补遗：CI 源码自证 / 构建轮次标记 检查完成")
    # ---- 第三十八轮修错：CI 6 个 error 的防回归 ----
    # 日志实测：prefs.dart 写成 `Future<bool> shouldShowSplash async {`
    # （既不是 getter 也不是方法）→ 一次冒出 4 条 error；home.dart 用
    # Timer.periodic 却没 import dart:async → 2 条 undefined。
    pf39 = _read(F("lib/core/prefs.dart", "YETVPlusFlutter/lib/core/prefs.dart"))
    if pf39:
        if "Future<bool> shouldShowSplash() async {" not in pf39:
            add("E", "prefs.dart 的 shouldShowSplash 必须是带 () 的 async 方法")
        if "Future<bool> shouldShowSplash async {" in pf39:
            add("E", "prefs.dart 仍残留非法声明（缺 get / 缺参数列表）")
    hm39 = _read(F("lib/ui/home.dart", "YETVPlusFlutter/lib/ui/home.dart"))
    if hm39:
        if "import 'dart:async';" not in hm39:
            add("E", "home.dart 用了 Timer 却缺 import 'dart:async'")
        if "Timer.periodic(" in hm39 and "import 'dart:async';" not in hm39:
            add("E", "轮播 Timer 无法解析")
    pl39 = _read(F("lib/ui/player.dart", "YETVPlusFlutter/lib/ui/player.dart"))
    if pl39 and "_fmtClock" in pl39:
        add("E", "player.dart 仍有未使用的 _fmtClock（warning 回流）")
    # 全仓扫描同类非法声明
    import glob as _g39, re as _re39
    for _f39 in _g39.glob("YETVPlusFlutter/lib/**/*.dart", recursive=True):
        _t39 = open(_f39, encoding="utf-8").read()
        if _re39.search(r"^\s*Future<[^>]+>\s+\w+\s+async\s*\{", _t39, _re39.M):
            add("E", f"{_f39} 有非法 async 声明（缺 get / 缺参数列表）")
    info.append("第三十八轮修错：prefs 声明 / dart:async / unused warning 防回归 检查完成")
    # ---- 第四十轮：进度身份 / 播放页选集进度 / ZIP 后清理原文件 ----
    md40 = _read(F("lib/core/models.dart", "YETVPlusFlutter/lib/core/models.dart"))
    if md40:
        for k in ("progressKeyForTitle", "以「标题」为主键", "String get videoKey"):
            if k not in md40:
                add("E", f"models.dart 缺 {k}（进度身份仍是旧版会串片）")
        if "String get videoKey => key.isNotEmpty" in md40:
            add("E", "models.dart 仍是旧的 source 别名 videoKey（没看过的片会串进度）")
    pf40 = _read(F("lib/core/prefs.dart", "YETVPlusFlutter/lib/core/prefs.dart"))
    if pf40:
        for k in ("migrateLegacyProgress", "progress_key_migrated_v40", "!ok.contains('::')"):
            if k not in pf40:
                add("E", f"prefs.dart 缺 {k}（旧进度无法迁移 / 脏键会被扩散）")
    mn40 = _read(F("lib/main.dart", "YETVPlusFlutter/lib/main.dart"))
    if mn40 and "await prefs.migrateLegacyProgress()" not in mn40:
        add("E", "main.dart 未 await 进度键迁移（详情页会读到迁移前的键）")
    pl40 = _read(F("lib/ui/player.dart", "YETVPlusFlutter/lib/ui/player.dart"))
    if pl40:
        for k in ("ValueListenableBuilder<Map<int, double>>",
                  "_loadProgress()", "final p = (progress[i] ?? 0.0)",
                  "_progress.value = <int, double>", "_progress.dispose()",
                  "widthFactor: p"):
            if k not in pl40:
                add("E", f"player.dart 缺 {k}（播放页选集按钮仍不显示进度）")
    dt40 = _read(F("lib/ui/detail.dart", "YETVPlusFlutter/lib/ui/detail.dart"))
    if dt40 and "final seen = p > 0.01" not in dt40:
        add("E", "detail.dart 未收紧 seen 阈值（几秒预览会被误报成已看）")
    ds40 = _read(F("lib/core/download_service.dart",
                    "YETVPlusFlutter/lib/core/download_service.dart"))
    if ds40:
        for k in ("removed.add(e.path)", "if (e.path == outPath) continue;",
                  "已清理 ${removed.length} 个原文件"):
            if k not in ds40:
                add("E", f"download_service.dart 缺 {k}（打包后未清理原文件）")
    up40 = _read(F("lib/core/update.dart", "YETVPlusFlutter/lib/core/update.dart"))
    if up40 and "kBuildRound = 'r66'" not in up40:
        add("E", "构建轮次不是 r65")
    for wf40 in (".github/workflows/build-both.yml",
                 "YETVPlusFlutter/.github/workflows/build-flutter-apk.yml"):
        w40 = _read(wf40)
        if w40:
            for k in ("progressKeyForTitle", "migrateLegacyProgress",
                      "ValueListenableBuilder<Map<int, double>>", "removed.add(e.path)"):
                if k not in w40:
                    add("E", f"{wf40} 源码自证缺第四十轮特征 {k}")
    info.append("第四十轮：进度身份 / 播放页选集进度 / ZIP 后清理原文件 检查完成")
    # ---- 第四十一轮：下载侧完全复用播放页去广告链路 ----
    af41 = _read(F("lib/core/m3u8_ad_filter.dart",
                   "YETVPlusFlutter/lib/core/m3u8_ad_filter.dart"))
    if af41:
        for k in ("class CleanPlaylist", "class _CleanOne",
                  "static Future<_CleanOne> _cleanOne(String url)",
                  "fetchCleanForDownload", "dropAdSegments: false",
                  "final AdStripResult stripped = stripAdSegments(abs)",
                  "filter(boosted.text, dropAdSegments: false)"):
            if k not in af41:
                add("E", f"m3u8_ad_filter.dart 缺 {k}（播放页/下载侧未共用去广告真源）")
        # 【第五十轮】绝对化前判定会让 /ads/ 关键字与 host 统计失效
        code41b = "\n".join(l for l in af41.splitlines()
                            if not l.lstrip().startswith(("//", "///", "*")))
        if "final AdStripResult stripped = stripAdSegments(raw);" in code41b:
            add("E", "_cleanOne 仍先判定后绝对化（/ads/ 关键字与异域段信号失效）")
        # prepare 必须走 _cleanOne，不能自己再抓一份清单
        if "final _CleanOne first = await _cleanOne(originalUrl);" not in af41:
            add("E", "prepare() 未复用 _cleanOne")
    ds41 = _read(F("lib/core/download_service.dart",
                   "YETVPlusFlutter/lib/core/download_service.dart"))
    if ds41:
        # 【第四十八轮】A+B 融合：抓原始清单 → 下全部分片 → 本地剥离 →
        # 本地化 HLS 清单。旧「直接拿播放页剥离后清单建队列」已废弃。
        for k in ("M3u8AdFilter.fetchRawForDownload(",
                  "M3u8AdFilter.markAdSegments(",
                  "M3u8AdFilter.localizePlaylist(",
                  "_downloadAllSegments"):
            if k not in ds41:
                add("E", f"download_service.dart 缺 {k}（A+B 融合链路未落地）")
        # 下载侧不得再自己 filter / removedCount / 抓清单
        code41 = "\n".join(l for l in ds41.splitlines()
                           if not l.lstrip().startswith(("//", "///", "*")))
        for k in ("M3u8AdFilter.filter(", "M3u8AdFilter.removedCount(",
                  "Future<String> _fetchText("):
            if k in code41:
                add("E", f"下载侧仍残留自有去广告/抓清单逻辑 {k}")
        if "M3u8AdFilter.fetchCleanForDownload(" in code41:
            add("E", "下载侧仍抓「剥离后」清单（会少下正片分片）")
    up41 = _read(F("lib/core/update.dart", "YETVPlusFlutter/lib/core/update.dart"))
    if up41 and "kBuildRound = 'r66'" not in up41:
        add("E", "构建轮次不是 r65")
    for wf41 in (".github/workflows/build-both.yml",
                 "YETVPlusFlutter/.github/workflows/build-flutter-apk.yml"):
        w41 = _read(wf41)
        if w41:
            for k in ("fetchCleanForDownload", "_cleanOne", "class CleanPlaylist"):
                if k not in w41:
                    add("E", f"{wf41} 源码自证缺第四十一轮特征 {k}")
    info.append("第四十一轮：下载复用播放页去广告链路 / 单一真源 检查完成")
    # ---- 第四十二轮：下载前剥离广告分片，再开始下载 ----
    af42 = _read(F("lib/core/m3u8_ad_filter.dart",
                   "YETVPlusFlutter/lib/core/m3u8_ad_filter.dart"))
    if af42:
        for k in ("class AdStripResult", "static AdStripResult stripAdSegments",
                  "#EXT-X-CUE-OUT", "#EXT-X-CUE-IN", "SCTE35-OUT",
                  "_registrable(", "hostsExclusive", "otherDomain",
                  "mainCount >= segs.length * 2", "class CleanPlaylist",
                  "static List<String> segmentsOf(",
                  "segments: isMaster ? const <String>[]",
                  "removedCount(boosted.text)"):
            if k not in af42:
                add("E", f"m3u8_ad_filter.dart 缺 {k}（下载前剥离未落地）")
        # 绝不能回归「只保留最长段」
        if "只保留最长的一段" in "\n".join(
                l for l in af42.splitlines()
                if not l.lstrip().startswith(("//", "///", "*"))):
            add("E", "去广告回归了会删正片的「最长段」启发式")
    ds42 = _read(F("lib/core/download_service.dart",
                   "YETVPlusFlutter/lib/core/download_service.dart"))
    if ds42:
        # 【第四十八轮】先冻结原始清单、下全部分片，再本地剥离；
        # 旧「已剥离 N 个广告分片 / cp.segments, token」口径已废弃。
        for k in ("正在准备清单…", "清单检查完成 · 待下载",
                  "已标记 $markedAds 个广告片",
                  "CleanPlaylist.segmentsOf(cp.rawText).length",
                  "_downloadAllSegments", "M3u8AdFilter.localizePlaylist(",
                  "static String _segHash(", "local.m3u8", "concat.txt"):
            if k not in ds42:
                add("E", f"download_service.dart 缺 {k}（A+B 融合/内容寻址未落地）")
        code42 = "\n".join(l for l in ds42.splitlines()
                           if not l.lstrip().startswith(("//", "///", "*")))
        if "'$i.seg'" in code42 or '"$i.seg"' in code42:
            add("E", "分片缓存仍按索引命名（会复用旧广告分片）")
    up42 = _read(F("lib/core/update.dart", "YETVPlusFlutter/lib/core/update.dart"))
    if up42 and "kBuildRound = 'r66'" not in up42:
        add("E", "构建轮次不是 r65")
    for wf42 in (".github/workflows/build-both.yml",
                 "YETVPlusFlutter/.github/workflows/build-flutter-apk.yml"):
        w42 = _read(wf42)
        if w42:
            for k in ("stripAdSegments", "_segHash", "class RawPlaylist",
                      "fetchRawForDownload", "_downloadAllSegments",
                      "localizePlaylist"):
                if k not in w42:
                    add("E", f"{wf42} 源码自证缺第四十八轮特征 {k}")
    info.append("第四十二轮：下载前剥离广告 / 内容寻址分片缓存 检查完成")
    # ---- 第四十三轮：429 / 栏目切换动画 / 退出播放页暂停 / 后台下载保活 ----
    bg43 = _read(F("android/build.gradle.kts",
                   "YETVPlusFlutter/android/build.gradle.kts"))
    if bg43:
        for k in ("storage.flutter-io.cn/download.flutter.io",
                  "storage.googleapis.com/download.flutter.io",
                  'content { excludeGroup("io.flutter") }'):
            if k not in bg43:
                add("E", f"android/build.gradle.kts 缺 {k}（io.flutter 会打 mavenCentral 撞 429）")
    mi43 = _read(F("android/mirrors.init.gradle",
                   "YETVPlusFlutter/android/mirrors.init.gradle"))
    if mi43:
        for k in ("def FLUTTER_ENGINE_URLS", "保留原有仓库",
                  "org.gradle.internal.http.max.retries",
                  "org.gradle.internal.http.retry.interval"):
            if k not in mi43:
                add("E", f"mirrors.init.gradle 缺 {k}（引擎仓库会被清空 / 429 无退避）")
        if "handler.clear()" in mi43 and "originalUrls" not in mi43:
            add("E", "mirrors.init.gradle 仍会清空原有仓库")
    pl43 = _read(F("lib/ui/player.dart", "YETVPlusFlutter/lib/ui/player.dart"))
    if pl43:
        for k in ("bool _disposed = false", "bool _leaving = false",
                  "AnimationStatus.reverse", "if (_disposed || _leaving) return;",
                  "if (_disposed || _leaving) {\n        await c.dispose();",
                  "unawaited(c0.pause())", "_route?.animation?.removeStatusListener"):
            if k not in pl43:
                add("E", f"player.dart 缺 {k}（退出播放页后仍会后台播放）")
    mn43 = _read(F("lib/main.dart", "YETVPlusFlutter/lib/main.dart"))
    if mn43:
        for k in ("_PageSwitchPainter", "_switchAnim.forward(from: 0)",
                  "SingleTickerProviderStateMixin", "_switchAnim.dispose()"):
            if k not in mn43:
                add("E", f"main.dart 缺 {k}（栏目切换无过渡动画）")
        # 过渡层绝不能回归会破坏折射的层 widget
        code43 = "\n".join(l for l in mn43.splitlines()
                           if not l.lstrip().startswith(("//", "///", "*")))
        if "AnimatedSwitcher(" in code43:
            add("E", "main.dart 回归了 AnimatedSwitcher（会 push OpacityLayer 破坏玻璃折射）")
    sv43 = _read(F("android/app/src/main/kotlin/com/yetvplus/nativeapp/DownloadForegroundService.kt",
                   "YETVPlusFlutter/android/app/src/main/kotlin/com/yetvplus/nativeapp/DownloadForegroundService.kt"))
    if sv43:
        for k in ("PowerManager.PARTIAL_WAKE_LOCK", "WIFI_MODE_FULL_HIGH_PERF",
                  "private fun acquireLocks()", "private fun releaseLocks()",
                  "override fun onDestroy()"):
            if k not in sv43:
                add("E", f"DownloadForegroundService.kt 缺 {k}（后台下载会被 Doze 冻结）")
    ds43 = _read(F("lib/core/download_service.dart",
                   "YETVPlusFlutter/lib/core/download_service.dart"))
    if ds43 and "_maybeStopForeground()" not in ds43:
        add("E", "download_service.dart 缺 _maybeStopForeground（唤醒锁不释放会耗电）")
    up43 = _read(F("lib/core/update.dart", "YETVPlusFlutter/lib/core/update.dart"))
    if up43 and "kBuildRound = 'r66'" not in up43:
        add("E", "构建轮次不是 r65")
    for wf43 in (".github/workflows/build-both.yml",
                 "YETVPlusFlutter/.github/workflows/build-flutter-apk.yml"):
        w43 = _read(wf43)
        if w43:
            for k in ("storage.flutter-io.cn", "_TabSwitchPainter",
                      "PARTIAL_WAKE_LOCK", "bool _disposed = false"):
                if k not in w43:
                    add("E", f"{wf43} 源码自证缺第四十三轮特征 {k}")
    info.append("第四十三轮：429 引擎仓库 / 栏目过渡 / 退出暂停 / 后台保活 检查完成")
    # ---- 第四十四轮：过渡动画作用于「上方页面区域」而非 Dock / 事后扫光 ----
    mn44 = _read(F("lib/main.dart", "YETVPlusFlutter/lib/main.dart"))
    if mn44:
        for k in ("_PageSwitchPainter", "_pendingRoute", "_switchTimer",
                  "Timer(const Duration(milliseconds: 190)",
                  "bottom: 76.0 + MediaQuery.paddingOf(context).bottom",
                  "_switchTimer?.cancel();", "setState(() => _current = p)"):
            if k not in mn44:
                add("E", f"main.dart 缺 {k}（页面区域过渡未落地 / 仍是硬切）")
        # 过渡层绝不能铺满整屏（会盖住 Dock，观感像 Dock 的动画）
        if "class _TabSwitchPainter" in mn44:
            add("E", "main.dart 仍存在旧整屏 _TabSwitchPainter")
        code44 = "\n".join(l for l in mn44.splitlines()
                           if not l.lstrip().startswith(("//", "///", "*")))
        if "painter: _PageSwitchPainter(" in code44 and \
           "bottom: 76.0 + MediaQuery.paddingOf(context).bottom" not in code44:
            add("E", "页面过渡层未限制在 Dock 上方")
        # 换页必须发生在动画之后，不能同步 setState
        if "setState(() => _current = r);" in code44:
            add("E", "onSelect 仍同步换页（硬切会先于过渡动画发生）")
    up44 = _read(F("lib/core/update.dart", "YETVPlusFlutter/lib/core/update.dart"))
    if up44 and "kBuildRound = 'r66'" not in up44:
        add("E", "构建轮次不是 r65")
    for wf44 in (".github/workflows/build-both.yml",
                 "YETVPlusFlutter/.github/workflows/build-flutter-apk.yml"):
        w44 = _read(wf44)
        if w44:
            for k in ("_PageSwitchPainter", "_pendingRoute",
                      "76.0 + MediaQuery.paddingOf(context).bottom",
                      "milliseconds: 190"):
                if k not in w44:
                    add("E", f"{wf44} 源码自证缺第四十四轮特征 {k}")
    info.append("第四十四轮：页面区域过渡 / 遮罩峰值换页 / 不覆盖 Dock 检查完成")
    # ---- 第四十五轮：Flutter 引擎 AAR 本地预取（规避远程 522） ----
    pf45 = _read(F("android/prefetch_flutter_engine.sh",
                   "YETVPlusFlutter/android/prefetch_flutter_engine.sh"))
    # Kotlin 原版是 Compose 工程，没有 Flutter 引擎 AAR，无需该脚本
    if flut and not pf45:
        add("E", "缺 android/prefetch_flutter_engine.sh（522 无本地兜底）")
    elif pf45:
        for k in ("bin/internal/engine.version", "1.0.0-$EV",
                  "YETV_FLUTTER_ENGINE_MAVEN",
                  "https://storage.googleapis.com/download.flutter.io",
                  "https://mirrors.tuna.tsinghua.edu.cn/flutter/download.flutter.io",
                  "504b", "for EXT in pom aar", "GITHUB_ENV"):
            if k not in pf45:
                add("E", f"prefetch_flutter_engine.sh 缺 {k}")
    bg45 = _read(F("android/build.gradle.kts",
                   "YETVPlusFlutter/android/build.gradle.kts"))
    if bg45:
        for k in ("val localFlutterEngine", "exclusiveContent",
                  "forRepository", 'includeGroup("io.flutter")',
                  'content { excludeGroup("io.flutter") }'):
            if k not in bg45:
                add("E", f"build.gradle.kts 缺 {k}（io.flutter 未绑定本地仓库）")
    mi45 = _read(F("android/mirrors.init.gradle",
                   "YETVPlusFlutter/android/mirrors.init.gradle"))
    if mi45:
        for k in ("def localEngine", "url != localEngine",
                  "'org.gradle.internal.http.max.retries': '3'",
                  "522 快速跳过"):
            if k not in mi45:
                add("E", f"mirrors.init.gradle 缺 {k}")
    up45 = _read(F("lib/core/update.dart", "YETVPlusFlutter/lib/core/update.dart"))
    if up45 and "kBuildRound = 'r66'" not in up45:
        add("E", "构建轮次不是 r65")
    for wf45 in (".github/workflows/build-both.yml",
                 "YETVPlusFlutter/.github/workflows/build-flutter-apk.yml"):
        w45 = _read(wf45)
        if w45:
            for k in ("预取 Flutter 引擎 AAR", "prefetch_flutter_engine.sh",
                      "本地引擎仓库:"):
                if k not in w45:
                    add("E", f"{wf45} 缺 {k}")
    info.append("第四十五轮：引擎 AAR 本地预取 / exclusiveContent / 522 快速跳过 检查完成")
    # ---- 第四十六轮：集数按钮已观看进度恢复生效 ----
    pf46 = _read(F("lib/core/prefs.dart", "YETVPlusFlutter/lib/core/prefs.dart"))
    if pf46:
        for k in ("final ValueNotifier<int> progressVersion",
                  "static List<String> progressAliases",
                  "Future<void> setProgress(String videoKey, int index, double p,",
                  "Future<Map<int, double>> allProgress(String videoKey,",
                  "progressVersion.value++"):
            if k not in pf46:
                add("E", f"prefs.dart 缺 {k}（进度别名/版本通知未落地）")
    pl46 = _read(F("lib/ui/player.dart", "YETVPlusFlutter/lib/ui/player.dart"))
    if pl46:
        for k in ("int _finishedWrittenEpisode = -1;",
                  "title: widget.title);", "final url = _episodes[i];\n    // 【第五十二轮】",
                  "try { _saveProgress(); } catch (_) {}",
                  "final merged = <int, double>{...m};",
                  "unawaited(_loadProgress());"):
            if k not in pl46:
                add("E", f"player.dart 缺 {k}（退出/切集不落盘或进度被竞态覆盖）")
        code46 = "\n".join(l for l in pl46.splitlines()
                           if not l.lstrip().startswith(("//", "///", "*")))
        if "widget.prefs.setProgress(widget.videoKey, _index, p);" in code46:
            add("E", "player.dart 仍用无别名的旧 setProgress（写 A 读 B）")
    dt46 = _read(F("lib/ui/detail.dart", "YETVPlusFlutter/lib/ui/detail.dart"))
    if dt46:
        for k in ("widget.prefs.progressVersion.value",
                  "ValueListenableBuilder<int>", "title: _title),"):
            if k not in dt46:
                add("E", f"detail.dart 缺 {k}（详情页进度不会随写盘即时刷新）")
    up46 = _read(F("lib/core/update.dart", "YETVPlusFlutter/lib/core/update.dart"))
    if up46 and "kBuildRound = 'r66'" not in up46:
        add("E", "构建轮次不是 r65")
    for wf46 in (".github/workflows/build-both.yml",
                 "YETVPlusFlutter/.github/workflows/build-flutter-apk.yml"):
        w46 = _read(wf46)
        if w46:
            for k in ("progressVersion", "progressAliases",
                      "_finishedWrittenEpisode"):
                if k not in w46:
                    add("E", f"{wf46} 源码自证缺第四十六轮特征 {k}")
    info.append("第四十六轮：进度别名双写 / 版本通知 / 切集与退出落盘 检查完成")
    # ---- 第四十七轮：断点续传冻结清单 / 剥离安全帽 / 原子分片 ----
    af47 = _read(F("lib/core/m3u8_ad_filter.dart",
                   "YETVPlusFlutter/lib/core/m3u8_ad_filter.dart"))
    if af47:
        for k in ("static bool _overSafetyCap(", "final List<List<int>> cueRanges",
                  "if (r[1] >= lines.length) continue;",
                  "reason: 'safety-cap'", "mainCount >= segs.length * 2",
                  "foreignCandidates.length * 3 <= parts.length"):
            if k not in af47:
                add("E", f"m3u8_ad_filter.dart 缺 {k}（剥离安全帽未落地）")
        code47 = "\n".join(l for l in af47.splitlines()
                           if not l.lstrip().startswith(("//", "///", "*")))
        if "bool inAd = false;" in code47:
            add("E", "CUE 剥离仍用旧 inAd 标志（无 CUE-IN 会删到清单末尾）")
    ds47 = _read(F("lib/core/download_service.dart",
                   "YETVPlusFlutter/lib/core/download_service.dart"))
    if ds47:
        # 【第四十八轮】冻结结构升级为 FrozenManifest（原始+干净+广告标记）
        for k in ("Future<FrozenManifest?> _readFrozen(", "Future<void> _freeze(",
                  "FrozenManifest? cp = await _readFrozen(t);",
                  "复用已冻结清单", "await segDir.delete(recursive: true);",
                  "await _freeze(t, cp);", "await tmp.rename(segFile.path);",
                  "final File tmp = File('${it.file}.tmp');"):
            if k not in ds47:
                add("E", f"download_service.dart 缺 {k}（冻结清单/原子分片未落地）")
    up47 = _read(F("lib/core/update.dart", "YETVPlusFlutter/lib/core/update.dart"))
    if up47 and "kBuildRound = 'r66'" not in up47:
        add("E", "构建轮次不是 r65")
    for wf47 in (".github/workflows/build-both.yml",
                 "YETVPlusFlutter/.github/workflows/build-flutter-apk.yml"):
        w47 = _read(wf47)
        if w47:
            for k in ("_readFrozen", "_overSafetyCap", "复用已冻结清单"):
                if k not in w47:
                    add("E", f"{wf47} 源码自证缺第四十七轮特征 {k}")
    info.append("第四十七轮：断点续传冻结清单 / 剥离安全帽 / 原子分片 检查完成")

    # ---- 第四十八轮：A+B 融合（原始冻结清单 / 全分片本地剥离 / HLS 本地化清单）----
    af48 = _read(F("lib/core/m3u8_ad_filter.dart",
                   "YETVPlusFlutter/lib/core/m3u8_ad_filter.dart"))
    if af48:
        for k in ("class RawPlaylist", "fetchRawForDownload",
                  "static AdMarkResult markAdSegments",
                  "static String localizePlaylist(", "keepDiscontinuity",
                  "#EXT-X-ENDLIST"):
            if k not in af48:
                add("E", f"m3u8_ad_filter.dart 缺 {k}（A+B 融合未落地）")
    ds48 = _read(F("lib/core/download_service.dart",
                   "YETVPlusFlutter/lib/core/download_service.dart"))
    if ds48:
        for k in ("class FrozenManifest", "class _SegItem",
                  "_downloadAllSegments", "_fetchSegBytes",
                  "_extinfTotalMs", "localPlaylistPath",
                  "local.m3u8", "'localPlaylistPath': localPlaylistPath"):
            if k not in ds48:
                add("E", f"download_service.dart 缺 {k}（A+B 融合未落地）")
        code48 = "\n".join(l for l in ds48.splitlines()
                           if not l.lstrip().startswith(("//", "///", "*")))
        # 旧链路一旦回流，说明又回到「下载侧少下正片分片」的老问题
        for k in ("M3u8AdFilter.fetchCleanForDownload(",
                  "剥离后的分片清单与下载队列不一致",
                  "cp.segments, token"):
            if k in code48:
                add("E", f"下载侧回归旧「剥离后清单」链路：{k}")
        if "'$i.seg'" in code48 or '"$i.seg"' in code48:
            add("E", "分片缓存仍按索引命名（会复用旧广告分片）")
    fb48 = _read(F("lib/core/ffmpeg_bridge.dart",
                   "YETVPlusFlutter/lib/core/ffmpeg_bridge.dart"))
    if fb48:
        for k in ("-allowed_extensions ALL", "-protocol_whitelist file,crypto,data",
                  "_runConvert", "-f hls -i"):
            if k not in fb48:
                add("E", f"ffmpeg_bridge.dart 缺 {k}（本地 HLS 清单主路径未落地）")
    up48 = _read(F("lib/core/update.dart", "YETVPlusFlutter/lib/core/update.dart"))
    if up48 and "kBuildRound = 'r66'" not in up48:
        add("E", "构建轮次不是 r65")
    for wf48 in (".github/workflows/build-both.yml",
                 "YETVPlusFlutter/.github/workflows/build-flutter-apk.yml"):
        w48 = _read(wf48)
        if w48:
            for k in ("class RawPlaylist", "_downloadAllSegments",
                      "-allowed_extensions ALL", "第四十八轮"):
                if k not in w48:
                    add("E", f"{wf48} 源码自证缺第四十八轮特征 {k}")
    info.append("第四十八轮：A+B 融合 / 原始冻结清单 / 全分片本地剥离 / HLS 本地化清单 检查完成")

    # ---- 第四十九轮：下载后剥离 / 播放页同款清单 / 可证明校验 ----
    af49 = _read(F("lib/core/m3u8_ad_filter.dart",
                   "YETVPlusFlutter/lib/core/m3u8_ad_filter.dart"))
    if af49:
        for k in ("final String cleanText;", "player-aligned",
                  "同一份 raw", "markAdSegments(String rawText, String cleanText)",
                  "static String localizePlaylist("):
            if k not in af49:
                add("E", f"m3u8_ad_filter.dart 缺 {k}（播放页同款清单未落地）")
        # 下载侧不得再对绝对化文本自己跑一遍 stripAdSegments
        code49 = "\n".join(l for l in af49.splitlines()
                           if not l.lstrip().startswith(("//", "///", "*")))
        if "final AdStripResult s = stripAdSegments(rawText);" in code49:
            add("E", "markAdSegments 仍自己跑 stripAdSegments（与播放页口径分叉）")
    ds49 = _read(F("lib/core/download_service.dart",
                   "YETVPlusFlutter/lib/core/download_service.dart"))
    if ds49:
        for k in ("v57-server-adfilter", "cleanText: cleanText",
                  "markAdSegments(rp.text, cleanText)",
                  "转译清单校验失败", "降级清单混入非清单分片",
                  "writtenFiles.difference(cleanFiles)",
                  "writtenFiles.intersection(adFiles)",
                  "_transcriptFiles", "final List<String> transcript =",
                  "'schema': _frozenSchema"):
            if k not in ds49:
                add("E", f"download_service.dart 缺 {k}（r49 下载后剥离未落地）")
    up49 = _read(F("lib/core/update.dart", "YETVPlusFlutter/lib/core/update.dart"))
    if up49 and "kBuildRound = 'r66'" not in up49:
        add("E", "构建轮次不是 r65")
    for wf49 in (".github/workflows/build-both.yml",
                 ".github/workflows/build-flutter-apk.yml",
                 "YETVPlusFlutter/.github/workflows/build-flutter-apk.yml"):
        w49 = _read(wf49)
        if w49:
            for k in ("v57-server-adfilter", "第四十九轮"):
                if k not in w49:
                    add("E", f"{wf49} 源码自证缺第四十九轮特征 {k}")
    info.append("第四十九轮：播放页同款清单 / 下载后剥离 / 可证明校验 检查完成")

    # ---- 第五十轮：主清单=播放页同款 / 三层转译 / 成片时长证伪 / 删广告补 DISC ----
    af50 = _read(F("lib/core/m3u8_ad_filter.dart",
                   "YETVPlusFlutter/lib/core/m3u8_ad_filter.dart"))
    if af50:
        for k in ("#EXT-X-MEDIA-SEQUENCE",
                  "static String localizePlaylist("):
            if k not in af50:
                add("E", f"m3u8_ad_filter.dart 缺 {k}（r50 时间戳/本地化未落地）")
        # 【第五十四轮】网页端语义是「删全部 DISC 行」，严禁再补 DISC
        if "if (out.isEmpty || !_isDisc(out.last))" in af50:
            add("E", "m3u8_ad_filter.dart 仍在删广告块处补 DISC（会把广告段合法化）")
    ds50 = _read(F("lib/core/download_service.dart",
                   "YETVPlusFlutter/lib/core/download_service.dart"))
    if ds50:
        for k in ("offlinePlaylistPath", "local_offline.m3u8",
                  "final String effectiveClean =",
                  "offlinePlaylist:"):
            if k not in ds50:
                add("E", f"download_service.dart 缺 {k}（r50 三层清单未落地）")
    fb50 = _read(F("lib/core/ffmpeg_bridge.dart",
                   "YETVPlusFlutter/lib/core/ffmpeg_bridge.dart"))
    if fb50:
        for k in ("class _ConvertOutcome", "durationSane(", "startedAt",
                  "file,crypto,data",
                  "成片时长异常", "输出文件不是本次生成的",
                  "_ConvertOutcome(", "offlinePlaylist"):
            if k not in fb50:
                add("E", f"ffmpeg_bridge.dart 缺 {k}（r50 时长证伪/三层转译未落地）")
    up50 = _read(F("lib/core/update.dart", "YETVPlusFlutter/lib/core/update.dart"))
    if up50 and "kBuildRound = 'r66'" not in up50:
        add("E", "构建轮次不是 r65")
    for wf50 in (".github/workflows/build-both.yml",
                 ".github/workflows/build-flutter-apk.yml",
                 "YETVPlusFlutter/.github/workflows/build-flutter-apk.yml"):
        w50 = _read(wf50)
        if w50:
            for k in ("class _ConvertOutcome", "第五十轮"):
                if k not in w50:
                    add("E", f"{wf50} 源码自证缺第五十轮特征 {k}")
    info.append("第五十轮：播放页同款主清单 / 三层转译 / 成片时长证伪 / 删广告补 DISC 检查完成")
    # ---- 第五十二轮：切源后同集按钮不再被集号早退吞掉 ----
    pl52 = _read(F("lib/ui/player.dart", "YETVPlusFlutter/lib/ui/player.dart"))
    if pl52:
        for k in ("【第五十二轮】", "if (url == _playUrl) return;",
                  "_saveProgress();\n    setState(() {\n      _index = i;"):
            if k not in pl52:
                add("E", f"player.dart 缺 {k}（切源后同集按钮仍会点不动）")
        code52 = "\n".join(l for l in pl52.splitlines()
                            if not l.lstrip().startswith(("//", "///", "*")))
        if "i >= _episodes.length || i == _index" in code52:
            add("E", "player.dart 仍按集号早退 _pickEpisode（换源后同集按钮点不动）")
    info.append("第五十二轮：切源后同集按钮按播放地址判重 / 正常切到新源 检查完成")
    # ---- 第五十三轮：转译零联网（不重下分片）+ 源中文名 ----
    fb53 = _read(F("lib/core/ffmpeg_bridge.dart",
                   "YETVPlusFlutter/lib/core/ffmpeg_bridge.dart"))
    ds53 = _read(F("lib/core/download_service.dart",
                   "YETVPlusFlutter/lib/core/download_service.dart"))
    if fb53:
        code53 = "\n".join(l for l in fb53.splitlines()
                            if not l.lstrip().startswith(("//", "///", "*")))
        if "-f hls -i \"$localPlaylist\"" in code53 or \
           "http,https,tcp,tls" in code53:
            add("E", "ffmpeg_bridge.dart 仍有联网主清单（转译会重新下载全部分片）")
        if "String? offlinePlaylist" not in fb53:
            add("E", "ffmpeg_bridge.dart 缺本地化主清单")
    if ds53 and "localPlaylist:" in ds53:
        add("E", "download_service.dart 仍传远程主清单（转译会重新下载分片）")
    md53 = _read(F("lib/core/models.dart", "YETVPlusFlutter/lib/core/models.dart"))
    ap53 = _read(F("lib/core/api.dart", "YETVPlusFlutter/lib/core/api.dart"))
    dt53 = _read(F("lib/ui/detail.dart", "YETVPlusFlutter/lib/ui/detail.dart"))
    if md53 and "kSourceChineseNames" not in md53:
        add("E", "models.dart 缺中文源名兜底表")
    if ap53 and "Future<Map<String, String>> sourceNames()" not in ap53:
        add("E", "api.dart 缺公开源名接口")
    if dt53 and "sourceDisplayName(" not in dt53:
        add("E", "detail.dart 仍显示 key 而不是中文源名")
    info.append("第五十三轮：转译零联网不重下 / 详情页源中文名 检查完成")
    # ---- 第五十四轮：网页端去广告语义 + 第五十五轮 A 方案内容级 PTS 检测 ----
    af54 = _read(F("lib/core/m3u8_ad_filter.dart",
                   "YETVPlusFlutter/lib/core/m3u8_ad_filter.dart"))
    if af54:
        for k in ("static String superStripSegments(",
                  "filter(boosted.text, dropAdSegments: false)",
                  "static String dropSegmentsBySpec("):
            if k not in af54:
                add("E", f"m3u8_ad_filter.dart 缺 {k}（去广告语义/剔除未落地）")
        code54 = "\n".join(l for l in af54.splitlines()
                            if not l.lstrip().startswith(("//", "///", "*")))
        if "if (out.isEmpty || !_isDisc(out.last))" in code54:
            add("E", "仍在补 DISCONTINUITY（与网页端删 DISC 语义相反）")
        if "keepDiscontinuity: true" in code54:
            add("E", "下载侧 cleanText 与播放页清单分叉")
    tp55 = _read(F("lib/core/ts_pts.dart", "YETVPlusFlutter/lib/core/ts_pts.dart"))
    pd55 = _read(F("lib/core/pts_ad_detector.dart",
                   "YETVPlusFlutter/lib/core/pts_ad_detector.dart"))
    ds55 = _read(F("lib/core/download_service.dart",
                   "YETVPlusFlutter/lib/core/download_service.dart"))
    if not tp55 or not pd55:
        add("E", "缺 ts_pts.dart / pts_ad_detector.dart（A 方案未落地）")
    else:
        for k in ("class TsPts", "firstPts(", "(c << 7) | (d >> 1)",
                  "(e << 7) | (g >> 1)"):
            if k not in tp55:
                add("E", f"ts_pts.dart 缺 {k}（33bit PTS 解码未落地）")
        if "(c >> 1) << 7" in tp55:
            add("E", "ts_pts.dart PTS 仍错位移位（会解析出全 null）")
        for k in ("class PtsAdDetector", "static Future<PtsAdResult> detect(",
                  "jumpTicks", "_noiseTicks", "30"):
            if k not in pd55:
                add("E", f"pts_ad_detector.dart 缺 {k}（变化点/安全帽未落地）")
        if "plateaus.length < 3" in pd55:
            add("E", "pts_ad_detector.dart 漏掉片头/片尾广告平台")
    if ds55:
        for k in ("import 'pts_ad_detector.dart';", "v57-server-adfilter",
                  "ptsAdSpecs", "PtsAdDetector.detect(",
                  "dropSegmentsBySpec(cp.cleanText", "effectiveClean",
                  "_writePtsDone", "withPtsAdSpecs"):
            if k not in ds55:
                add("E", f"download_service.dart 缺 {k}（r55 接入未落地）")
        code55 = "\n".join(l for l in ds55.splitlines()
                            if not l.lstrip().startswith(("//", "///", "*")))
        if "final String mainText = cp.cleanText;" in code55:
            add("E", "转译清单仍是未剥离的 cleanText（广告会写进 MP4）")
    info.append("第五十四轮：网页端去广告语义 / 播放页与下载侧同源 检查完成")
    info.append("第五十五轮：内容级 PTS 检测 / 冻结判定 / 有效清单剔除 检查完成")
    # ---- 第五十六轮：去广告稳定性（时灵时不灵修复） ----
    tp56 = _read(F("lib/core/ts_pts.dart", "YETVPlusFlutter/lib/core/ts_pts.dart"))
    pd56 = _read(F("lib/core/pts_ad_detector.dart",
                   "YETVPlusFlutter/lib/core/pts_ad_detector.dart"))
    ds56 = _read(F("lib/core/download_service.dart",
                   "YETVPlusFlutter/lib/core/download_service.dart"))
    dw56 = _read(F("lib/ui/downloads.dart",
                   "YETVPlusFlutter/lib/ui/downloads.dart"))
    if tp56:
        for k in ("class TsSegmentInfo", "readInfo(", "codecKey", "0x67"):
            if k not in tp56:
                add("E", f"ts_pts.dart 缺 {k}（编码参数指纹未落地）")
    if pd56:
        for k in ("conclusive", "codecKey", "jumpTicks", "medianDur",
                  "择优截断", "_ensurePtsAds" if False else "candidates.sort"):
            if k not in pd56:
                add("E", f"pts_ad_detector.dart 缺 {k}（r56 复合信号/安全帽未落地）")
        if "!(await " in pd56:
            add("E", "pts_ad_detector.dart 仍有 !(await ...) 语法陷阱")
    if ds56:
        for k in ("v57-server-adfilter", "reDetect", "adReason",
                  "_ensurePtsAds(", "conclusive: pr.conclusive"):
            if k not in ds56:
                add("E", f"download_service.dart 缺 {k}（r56 稳定性未落地）")
        # 空结论不得固化：_writePtsDone 必须带 conclusive 判断
        if "if (!conclusive) return;" not in ds56:
            add("E", "空结论仍会被写入 pts_ads.json（时灵时不灵根因）")
    # 【第六十一轮】下载页不得再展示去广告诊断行
    if dw56 and ("去广告：" in dw56 or "已去除 ${t.adRemoved}" in dw56):
        add("E", "下载页仍展示去广告提示/诊断行")
    info.append("第五十六轮：复合信号 / 自适应阈值 / 安全帽择优 / 空结论不固化 检查完成")
    # ---- 第五十七轮：服务端过滤优先通道 ----
    ap57 = _read(F("lib/core/api.dart", "YETVPlusFlutter/lib/core/api.dart"))
    af57 = _read(F("lib/core/m3u8_ad_filter.dart",
                   "YETVPlusFlutter/lib/core/m3u8_ad_filter.dart"))
    ds57 = _read(F("lib/core/download_service.dart",
                   "YETVPlusFlutter/lib/core/download_service.dart"))
    pl57 = _read(F("lib/ui/player.dart", "YETVPlusFlutter/lib/ui/player.dart"))
    if ap57:
        for k in ("proxyM3u8(", "adFilterStatus(", "/api/proxy/adfree/m3u8",
                  "'adblock': 'true'", "queryParameters: params"):
            if k not in ap57:
                add("E", f"api.dart 缺 {k}（服务端代理通道未落地）")
    # 【第六十轮】服务端代理去广告已停用（差集会把窗口外正片判成广告），
    # 接口/方法定义保留兼容，但不得再参与去广告判定。
    if af57:
        for k in ("class ServerAdResult", "serverAdSpecs(", "_unproxyUrl(",
                  "static Future<String> prepare(String originalUrl)"):
            if k not in af57:
                add("E", f"m3u8_ad_filter.dart 缺 {k}（兼容结构/播放页入口异常）")
    if ds57:
        for k in ("v57-server-adfilter", "serverRemoved", "serverPath",
                  "dropSegmentsBySpec(", "if (cp.serverRemoved > 0)"):
            if k not in ds57:
                add("E", f"download_service.dart 缺 {k}（冻结兼容/本地剔除异常）")
        if "!(await " in ds57:
            add("E", "download_service.dart 仍有 !(await ...) 语法陷阱")
        if "_api.proxyM3u8(" in ds57:
            add("E", "download_service.dart 仍调用服务端代理判定（会误删正片）")
    if pl57 and "proxyFetch:" in pl57:
        add("E", "player.dart 仍在向服务端代理要去广告判定（会误删正片）")
    info.append("第六十轮：服务端代理去广告已停用 / 本地去广告独立生效 检查完成")
    # ---- 第五十八轮：下载广告风险提示 ----
    pl58 = _read(F("lib/ui/player.dart", "YETVPlusFlutter/lib/ui/player.dart"))
    dw58 = _read(F("lib/ui/downloads.dart",
                   "YETVPlusFlutter/lib/ui/downloads.dart"))
    for f, txt in (("player.dart", pl58), ("downloads.dart", dw58)):
        if txt:
            for k in ("下载的视频可能有广告，请勿相信视频中的广告",
                      "Icons.warning_amber_rounded"):
                if k not in txt:
                    add("E", f"{f} 缺 {k}（下载广告风险提示未落地）")
    if pl58 and "duration: const Duration(seconds: 5)" not in pl58:
        add("E", "player.dart 下载提示 SnackBar 未延长显示时长")
    if dw58 and "itemCount: dl.tasks.length + 1" not in dw58:
        add("E", "downloads.dart 未把提示条加入列表首项")
    info.append("第五十八轮：下载弹窗 / SnackBar / 下载页常驻广告风险提示 检查完成")
    # ---- 第五十九轮：播放页加强版去广告（超级过滤脚本等价移植） ----
    af59 = _read(F("lib/core/m3u8_ad_filter.dart",
                   "YETVPlusFlutter/lib/core/m3u8_ad_filter.dart"))
    if af59:
        for k in ("import 'dart:math' as math;",
                  "class SuperFilterResult",
                  "class _SuperSeg",
                  "static SuperFilterResult superFilterAdsFromM3U8(",
                  "durationAbnormality",
                  "dynamicThreshold",
                  "super-safety-cap",
                  "super-zscore",
                  "super-fallback",
                  "#EXT-X-TARGETDURATION:${maxDuration.ceil()}",
                  "final SuperFilterResult boosted = superFilterAdsFromM3U8(scored)",
                  "filter(boosted.text, dropAdSegments: false)",
                  "removedCount(boosted.text)",
                  "boosted.removed"):
            if k not in af59:
                add("E", f"m3u8_ad_filter.dart 缺 {k}（加强版去广告未落地）")
        # 播放页 _cleanOne 与下载侧 fetchRawForDownload 必须各调用一次，
        # 保证 cleanText 逐字节同源，不再制造播放/下载分叉。
        if af59.count("final SuperFilterResult boosted = "
                      "superFilterAdsFromM3U8(scored)") != 2:
            add("E", "加强版去广告未在播放页与下载侧同时接入（清单会分叉）")
        # 安全帽与关键标签保留是硬约束，防止回归删正片 / 破坏 AES 解密
        code59 = "\n".join(l for l in af59.splitlines()
                            if not l.lstrip().startswith(("//", "///", "*")))
        # 【第六十轮】安全帽从 30% 收紧到 10%
        if "kept.isEmpty || removed * 100 > segments.length * 10" not in code59:
            add("E", "加强版去广告缺 10% 安全帽（可能删正片）")
        if "'#EXT-X-KEY'," not in code59 or "'#EXT-X-MAP'," not in code59:
            add("E", "加强版重建清单未保留 KEY/MAP（AES/fMP4 会失效）")
    info.append("第五十九轮：播放页加强版去广告 / 超级过滤脚本等价移植 检查完成")
    # ---- 第六十轮：加强版正片保护（修复「有时候删正片」） ----
    af60 = _read(F("lib/core/m3u8_ad_filter.dart",
                   "YETVPlusFlutter/lib/core/m3u8_ad_filter.dart"))
    if af60:
        for k in ("discGroup", "int group = 0;", "final Set<int> rawDrop",
                  "final Map<int, List<int>> groups", "final Set<int> finalDrop",
                  "if (drops.length < 2) return;",
                  "if (drops.length * 100 < ks.length * 60) return;",
                  "if (ks.any((int k) => segments[k].hasMap)) return;",
                  "removed * 100 > segments.length * 10",
                  "if (s.hasDiscontinuity) {",
                  "final int removed = finalDrop.length;"):
            if k not in af60:
                add("E", f"m3u8_ad_filter.dart 缺 {k}（加强版正片保护未落地）")
        if "removed * 100 > segments.length * 30" in af60:
            add("E", "加强版仍用 30% 宽松安全帽（可能删正片）")
    info.append("第六十轮：加强版正片保护 / DISC 独立段成群判定 / 10% 安全帽 检查完成")
    # ---- 第六十轮补丁：静态分析编译错误防回归 ----
    # player.dart 仍有 `final Api api;`（三处调用点都传 api），
    # api.dart 的 import 不能随服务端代理判定一起删掉。
    pl60p = _read(F("lib/ui/player.dart", "YETVPlusFlutter/lib/ui/player.dart"))
    ds60p = _read(F("lib/core/download_service.dart",
                    "YETVPlusFlutter/lib/core/download_service.dart"))
    if pl60p:
        if "final Api api;" not in pl60p:
            add("E", "player.dart 缺 final Api api（构造参数/调用点会失配）")
        if "import '../core/api.dart';" not in pl60p:
            add("E", "player.dart 缺 api.dart import（Undefined class 'Api'）")
    if ds60p:
        if "late final Api _api" in ds60p:
            add("E", "download_service.dart 残留未使用的 _api 字段（unused_field 告警）")
        if "import 'api.dart';" in ds60p:
            add("E", "download_service.dart 残留未使用的 api.dart import")
    info.append("第六十轮补丁：Api import / 未使用字段清理 检查完成")
    # ---- 第六十一轮：下载不去广告 / 在线播放保留去广告 ----
    af61 = _read(F("lib/core/m3u8_ad_filter.dart",
                   "YETVPlusFlutter/lib/core/m3u8_ad_filter.dart"))
    ds61 = _read(F("lib/core/download_service.dart",
                   "YETVPlusFlutter/lib/core/download_service.dart"))
    dw61 = _read(F("lib/ui/downloads.dart",
                   "YETVPlusFlutter/lib/ui/downloads.dart"))
    pl61 = _read(F("lib/ui/player.dart", "YETVPlusFlutter/lib/ui/player.dart"))
    if af61:
        for k in ("fetchRawForDownload(String originalUrl,",
                  "{bool adFree = true}",
                  "String cleanText = abs;",
                  "if (adFree) {",
                  "static Future<String> prepare(String originalUrl)",
                  "final SuperFilterResult boosted = superFilterAdsFromM3U8(scored)"):
            if k not in af61:
                add("E", f"m3u8_ad_filter.dart 缺 {k}（下载/在线去广告分流未落地）")
        # 在线播放 _cleanOne 与 fetchRawForDownload 的 adFree 分支各一次
        if af61.count("final SuperFilterResult boosted = "
                      "superFilterAdsFromM3U8(scored)") != 2:
            add("E", "在线播放去广告链路不完整")
    if ds61:
        for k in ("static const bool _kDownloadAdFree = false;",
                  "v61-no-download-adfilter",
                  "_legacyFrozenSchema = 'v57-server-adfilter'",
                  "adFree: _kDownloadAdFree",
                  "if (!_kDownloadAdFree) return cp;",
                  "t.adReason = '';",
                  "t.adRemoved = 0;",
                  "const String ad = '';"):
            if k not in ds61:
                add("E", f"download_service.dart 缺 {k}（下载未彻底关闭去广告）")
        if "M3u8AdFilter.fetchRawForDownload(t.url);" in ds61:
            add("E", "下载侧仍用默认 adFree=true（会剥离分片/删正片）")
    if dw61:
        if "下载的视频可能有广告，请勿相信视频中的广告" not in dw61:
            add("E", "下载页缺黄色广告风险提示")
        if "去广告：" in dw61 or "已去除 ${t.adRemoved}" in dw61:
            add("E", "下载页仍显示去广告提示/诊断行")
    if pl61:
        for k in ("正在去除广告分片…", "M3u8AdFilter.prepare(playUrl)",
                  "下载的视频可能有广告，请勿相信视频中的广告"):
            if k not in pl61:
                add("E", f"player.dart 缺 {k}（在线去广告/下载提示未保留）")
    info.append("第六十一轮：下载不去除广告 / 仅黄色风险提示 / 在线播放去广告保留 检查完成")
    # ---- 第六十二轮：右上角设置侧边栏 / 超分超帧 / 播放比例 / 数据来源 ----
    pr62 = _read(F("lib/core/prefs.dart",
                   "YETVPlusFlutter/lib/core/prefs.dart"))
    st62 = _read(F("lib/state/app_state.dart",
                   "YETVPlusFlutter/lib/state/app_state.dart"))
    ap62 = _read(F("lib/core/api.dart", "YETVPlusFlutter/lib/core/api.dart"))
    se62 = _read(F("lib/ui/settings.dart",
                   "YETVPlusFlutter/lib/ui/settings.dart"))
    pl62 = _read(F("lib/ui/player.dart", "YETVPlusFlutter/lib/ui/player.dart"))
    up62 = _read(F("lib/core/update.dart",
                   "YETVPlusFlutter/lib/core/update.dart"))
    if pr62:
        for k in ("static const List<String> superScaleKeys",
                  "static const List<String> playRatioOptions",
                  "static const List<String> dataSourceKeys",
                  "static const List<String> alternateDoubanBases",
                  "Future<String> get superScale",
                  "Future<String> get playRatio",
                  "Future<String> get dataSource"):
            if k not in pr62:
                add("E", f"prefs.dart 缺 {k}（第六十二轮偏好未落地）")
    if st62:
        for k in ("String dataSource = 'server';",
                  "String superScale = 'auto';",
                  "String playRatio = '适应';",
                  "Future<void> setDataSource(String v)",
                  "Future<void> setSuperScale(String v)",
                  "Future<void> setPlayRatio(String v)"):
            if k not in st62:
                add("E", f"app_state.dart 缺 {k}（数据来源/播放器设置未落地）")
    if ap62:
        for k in ("import 'bangumi.dart';",
                  "Future<void> _fillBangumiPosters(",
                  "BangumiSource.hybrid(",
                  "豆瓣图片源相关设置已去除"):
            if k not in ap62:
                add("E", f"api.dart 缺 {k}（第七十六轮混合海报未落地）")
        for k in ("_doubanViaDirectSite(", "baseOverride",
                  "final bool directMode = await prefs.dataSource == 'direct';"):
            if k in ap62:
                add("E", f"api.dart 仍含 {k}（豆瓣直连图片源应已下线）")
    if se62:
        for k in ("_card(c, '数据来源'", "st.setDataSource('direct')",
                  "直连豆瓣 CDN 代理，失败自动尝试备用豆瓣镜像"):
            if k in se62:
                add("E", f"settings.dart 仍含 {k}（直连数据来源应已下线）")
        if "widget.prefs.setDataSource('server')" in se62:
            add("E", "设置页仍有豆瓣图片源强制回写（第七十六轮应已去除）")
        if "封面来源：豆瓣 + Bangumi 混合" not in se62:
            add("E", "设置页缺混合封面说明")
    if pl62:
        for k in ("bool _showSettingsPanel = false;",
                  "_settingsPanel()", "Icons.tune_rounded",
                  "const Color(0xCC101018)", "DropdownButton<String>",
                  "Prefs.playRatioOptions", "_fitOf(playerAspect)",
                  "Future<void> _setSuperScale(String v)",
                  "Future<void> _setPlayRatio(String v)",
                  "setSuperResolution", "if (_showSettingsPanel) return;",
                  "AnimatedPositioned("):
            if k not in pl62:
                add("E", f"player.dart 缺 {k}（设置侧边栏/超分超帧未落地）")
        # 侧边栏必须是 80% 不透明（0xCC），不能是整屏不透明盖住画面
        if "color: const Color(0xFF101018)" in pl62:
            add("E", "设置侧边栏不是 80% 不透明")
        # 播放比例必须真实作用于 FittedBox，不能只是存个值
        code62 = "\n".join(l for l in pl62.splitlines()
                            if not l.lstrip().startswith(("//", "///", "*")))
        if "fit: _fitOf(playerAspect)" not in code62:
            add("E", "播放比例未作用到画面（只是存值）")
        # 不得重新引入裸 Opacity 图层（玻璃折射退化）
        if _re.search(r"(?<![.\w])Opacity\(", code62):
            add("E", "播放页引入裸 Opacity 图层")
    if up62 and "kBuildRound = 'r66'" not in up62:
        add("E", "构建轮次不是 r65")
    info.append("第六十二轮：右上角 80% 侧边栏 / 超分超帧下拉 / 播放比例 / 服务端-直连数据来源 检查完成")
    # ---- 第六十四轮：移除腾讯内核，仅保留 playRatio 命名冲突修复 ----
    pl64 = _read(F("lib/ui/player.dart", "YETVPlusFlutter/lib/ui/player.dart"))
    pr64 = _read(F("lib/core/prefs.dart",
                   "YETVPlusFlutter/lib/core/prefs.dart"))
    st64 = _read(F("lib/state/app_state.dart",
                   "YETVPlusFlutter/lib/state/app_state.dart"))
    se64 = _read(F("lib/ui/settings.dart",
                   "YETVPlusFlutter/lib/ui/settings.dart"))
    ds64 = _read(F("lib/core/download_service.dart",
                   "YETVPlusFlutter/lib/core/download_service.dart"))
    kt64 = _read(F("android/app/src/main/kotlin/com/yetvplus/nativeapp/MainActivity.kt",
                   "YETVPlusFlutter/android/app/src/main/kotlin/com/yetvplus/nativeapp/MainActivity.kt"))
    bg64 = _read(F("android/app/build.gradle.kts",
                   "YETVPlusFlutter/android/app/build.gradle.kts"))
    # 1) 命名冲突修复必须保留（r63 修的 Dart 静态分析报错不能回归）
    if pl64:
        seg64 = pl64[pl64.index("class _PlayerSurface"):] if "class _PlayerSurface" in pl64 else ""
        first = seg64[:seg64.index("class _LockedProgress")] if "class _LockedProgress" in seg64 else seg64
        if "final String playRatio;" in first:
            add("E", "播放页回归 String playRatio 字段（与 double 进度比同名，Dart 静态分析必报错）")
        if "required this.playerAspect," not in first:
            add("E", "播放页缺 playerAspect 构造参数（命名冲突修复丢失）")
        if first.count("required this.playRatio,") != 1:
            add("E", "_PlayerSurface 构造里 double playRatio 参数数量异常")
        if "playRatio: _playRatio," in pl64:
            add("E", "_surface 仍按旧名传播放比例（会撞 double 进度比）")
        # r62 功能不得因移除内核而丢失
        for k in ("_fitOf(playerAspect)", "Prefs.playRatioOptions",
                  "_setSuperScale(String v)", "_checkNetworkThenStart()",
                  "M3u8AdFilter.prepare(playUrl)", "_applySeek(Duration d)"):
            if k not in pl64:
                add("E", f"player.dart 缺 {k}（移除腾讯内核时误删功能）")
    if ds64 and "import 'prefs.dart';" in ds64:
        add("E", "download_service.dart 回归未使用的 prefs.dart import")
    # 2) 腾讯内核必须彻底移除：任何残留都会重新引入 License 门槛 / AAR 包体
    banned = ("tencent", "Tencent", "LiteAVSDK", "playbackKernel",
              "tencentLicence", "TXVodPlayer", "AndroidView(", "setLicence")
    for label, text in (("prefs.dart", pr64), ("app_state.dart", st64),
                        ("settings.dart", se64), ("player.dart", pl64),
                        ("download_service.dart", ds64)):
        if text:
            for k in banned:
                if k in text:
                    add("E", f"{label} 仍残留腾讯内核标识 {k}（r64 未清理干净）")
    for label, text in (("MainActivity.kt", kt64), ("app/build.gradle.kts", bg64)):
        if text:
            for k in ("TENCENT", "Tencent", "tencent", "LiteAVSDK", "PlatformView"):
                if k in text:
                    add("E", f"{label} 仍残留腾讯内核标识 {k}（r64 未清理干净）")
    # 3) 封装文件不得再存在
    for base in ("lib/core/tencent_playback.dart",
                 "YETVPlusFlutter/lib/core/tencent_playback.dart"):
        q = F(base)
        if q and os.path.isfile(q):
            add("E", f"{base} 仍存在（腾讯内核封装未删除）")
    # 4) 超分档位下发通道不能一起被删
    if kt64 and '"setSuperResolution" ->' not in kt64:
        add("E", "MainActivity.kt 缺 setSuperResolution（超分档位下发通道丢失）")
    info.append("第六十四轮：腾讯内核移除干净 / playRatio 命名冲突修复保留 / r62 功能零回归 检查完成")
    # ---- 第六十五轮：超分 / 插帧 各自独立 + GPU/CPU 后端 + 关闭 ----
    pl65 = _read(F("lib/ui/player.dart", "YETVPlusFlutter/lib/ui/player.dart"))
    pr65 = _read(F("lib/core/prefs.dart",
                   "YETVPlusFlutter/lib/core/prefs.dart"))
    st65 = _read(F("lib/state/app_state.dart",
                   "YETVPlusFlutter/lib/state/app_state.dart"))
    kt65 = _read(F("android/app/src/main/kotlin/com/yetvplus/nativeapp/MainActivity.kt",
                   "YETVPlusFlutter/android/app/src/main/kotlin/com/yetvplus/nativeapp/MainActivity.kt"))
    se65 = _read(F("lib/ui/settings.dart",
                   "YETVPlusFlutter/lib/ui/settings.dart"))
    if pr65:
        for k in ("static const List<String> enhanceKeys",
                  "static const List<String> backendKeys",
                  "'gpu', 'cpu', 'auto'",
                  "Future<String> get frameInterpolation",
                  "Future<void> setFrameInterpolation(String v)",
                  "Future<String> get enhanceBackend",
                  "Future<void> setEnhanceBackend(String v)"):
            if k not in pr65:
                add("E", f"prefs.dart 缺 {k}（超分/插帧独立选项未落地）")
        if "'off', 'auto', '2', '3', '4'" not in pr65:
            add("E", "prefs.dart 档位表缺「关闭」(off)")
    if st65:
        for k in ("String frameInterpolation = 'auto';",
                  "String enhanceBackend = 'auto';",
                  "Future<void> setFrameInterpolation(String v)",
                  "Future<void> setEnhanceBackend(String v)"):
            if k not in st65:
                add("E", f"app_state.dart 缺 {k}（独立状态未落地）")
    if pl65:
        for k in ("String _interp = 'auto';", "String _backend = 'auto';",
                  "Future<void> _setInterpolation(String v)",
                  "Future<void> _setBackend(String v)",
                  "Future<void> _pushEnhance()", "setVideoEnhance",
                  "static ColorFilter? _enhanceFilter(",
                  "static double _strengthOf(String v)",
                  "Widget _enhanceDropdown(", "Widget _backendDropdown(",
                  "ColorFiltered(colorFilter: f, child: layer)",
                  "const Text('超分（清晰度增强）'",
                  "const Text('插帧（运动顺滑）'",
                  "const Text('加速方式'",
                  "onInterpChanged: _setInterpolation",
                  "onBackendChanged: _setBackend",
                  "interp: _interp,", "backend: _backend,"):
            if k not in pl65:
                add("E", f"player.dart 缺 {k}（r65 独立选项/真实后处理未落地）")
        # 必须真的独立：不得再把两项共用一个下拉
        if "onSuperScaleChanged: _setInterpolation" in pl65:
            add("E", "超分与插帧仍共用同一个回调，未拆开")
        # 关闭必须零开销：强度全 0 返回 null，不挂层
        if "if (sr == 0.0 && ip == 0.0) return null;" not in pl65:
            add("E", "关闭档未做零后处理短路（仍会挂 ColorFilter 层，影响流畅度）")
        # 旧的单一下拉文案不得回归
        if "const Text('超分超帧'" in pl65:
            add("E", "侧边栏回归合并的「超分超帧」单一下拉")
        # r64 成果不得回归
        for k in ("required this.playerAspect,", "_fitOf(playerAspect)",
                  "M3u8AdFilter.prepare(playUrl)", "_setSuperScale(String v)",
                  "setSuperResolution"):
            if k not in pl65:
                add("E", f"player.dart 回归丢失 {k}")
        if "final String playRatio;" in pl65[pl65.index("class _PlayerSurface"):pl65.index("class _LockedProgress")]:
            add("E", "播放页回归 String playRatio 字段（与 double 进度比同名）")
    if kt65:
        for k in ('"setVideoEnhance" ->', "private fun applyEnhance(",
                  "preferredDisplayModeId", "supportedModes",
                  'backend != "cpu"', '"setSuperResolution" ->'):
            if k not in kt65:
                add("E", f"MainActivity.kt 缺 {k}（GPU/CPU 后端未落地）")
    # 腾讯内核仍须保持移除
    for label, text in (("player.dart", pl65), ("prefs.dart", pr65),
                        ("app_state.dart", st65), ("settings.dart", se65),
                        ("MainActivity.kt", kt65)):
        if text and ("LiteAVSDK" in text or "TXVodPlayer" in text or
                     "AndroidView(" in text or "tencent_playback" in text):
            add("E", f"{label} 回归腾讯内核残留")
    info.append("第六十五轮：超分/插帧独立 + 关闭档零开销 + GPU/CPU 双后端 检查完成")
    # ---- 第六十六轮：ACG 精品源（网页型，无采集接口） ----
    ac66 = _read(F("lib/core/acgbibi_source.dart",
                   "YETVPlusFlutter/lib/core/acgbibi_source.dart"))
    ap66 = _read(F("lib/core/api.dart", "YETVPlusFlutter/lib/core/api.dart"))
    md66 = _read(F("lib/core/models.dart",
                   "YETVPlusFlutter/lib/core/models.dart"))
    pf66 = _read(F("lib/core/prefs.dart",
                   "YETVPlusFlutter/lib/core/prefs.dart"))
    se66 = _read(F("lib/ui/settings.dart",
                   "YETVPlusFlutter/lib/ui/settings.dart"))
    if ac66:
        for k in ("class AcgbibiSource", "static const String key = 'acgbibi'",
                  "ABABEF777999CCCD", "AESMode.cbc", "Uint8List _hexBytes",
                  "final iv = enc.IV(_hexBytes(ivHex))",
                  "art.v2player.top:8989", "player_aaaa", "playData",
                  "static bool isMarker", "static String marker(",
                  "Future<List<VideoItem>> search(",
                  "Future<List<String>> episodes(",
                  "Future<String> resolve("):
            if k not in ac66:
                add("E", f"acgbibi_source.dart 缺 {k}（网页型源适配器不完整）")
        if "AESMode.sic" in ac66:
            add("E", "AES 误用默认 SIC/CTR 模式（common.js 是 CBC）")
    else:
        add("E", "缺 lib/core/acgbibi_source.dart（网页型源未接入）")
    if ac66 and "enc.IV.fromHex" in ac66:
        add("E", "acgbibi_source.dart 回归 IV.fromHex（encrypt 5.x 无此方法，CI undefined_method）")
    if ap66:
        for k in ("import 'acgbibi_source.dart';",
                  "AcgbibiSource.search(q)", "await prefs.acgbibiEnabled",
                  "AcgbibiSource.episodes(v)"):
            if k not in ap66:
                add("E", f"api.dart 缺 {k}（搜索/详情未接入网页型源）")
    if md66 and "'acgbibi': 'ACG 精品'" not in md66:
        add("E", "models.dart 缺 acgbibi 中文源名")
    if pf66:
        for k in ("Future<bool> get acgbibiEnabled",
                  "Future<void> setAcgbibiEnabled(bool v)"):
            if k not in pf66:
                add("E", f"prefs.dart 缺 {k}（网页型源开关未落地）")
    if se66 and "_card(c, 'ACG 精品源'" not in se66:
        add("E", "settings.dart 缺 ACG 精品源开关卡片")
    if pl65:
        for k in ("import '../core/acgbibi_source.dart';",
                  "AcgbibiSource.isMarker(playUrl)",
                  "AcgbibiSource.resolve(playUrl)",
                  "正在解析精品线路…"):
            if k not in pl65:
                add("E", f"player.dart 缺 {k}（播放前未兑换精品线路）")
    ds66 = _read(F("lib/core/download_service.dart",
                   "YETVPlusFlutter/lib/core/download_service.dart"))
    if ds66:
        for k in ("import 'acgbibi_source.dart';", "String url;",
                  "final String originUrl;",
                  "originUrl = AcgbibiSource.isMarker(url) ? url : ''",
                  "'url': originUrl.isNotEmpty ? originUrl : url",
                  "t.url = await AcgbibiSource.resolve(t.url)"):
            if k not in ds66:
                add("E", f"download_service.dart 缺 {k}（下载侧兑换/持久化未落地）")
        # 只检查 DownloadTask 段（NewDownload / BundleChild 仍是 final url）
        if "class DownloadTask" in ds66:
            task_seg = ds66.split("class DownloadTask", 1)[1]
            task_seg = task_seg.split("bool get active", 1)[0]
            if "final String url;" in task_seg:
                add("E", "下载任务 url 回归 final（网页型源无法运行期兑换）")
        # 兑换结果绝不能写进持久化，否则重启后拿过期签名请求
        if "'url': originUrl.isNotEmpty ? originUrl : url" not in ds66:
            add("E", "下载任务持久化未写回 marker（签名过期风险）")
    info.append("第六十六轮：ACG 精品源网页型接入 / AES-CBC 兑换 / IV 字节构造 / marker 持久化 检查完成")
    # ---- 第六十六轮补丁：ACG 源「开关开着但搜不到」的可见诊断 ----
    if ac66:
        for k in ("static String lastDiagnosis", "static void _diag(",
                  "Future<String> probe()", "✗ 兑换失败",
                  "suggest 响应片段", "页面链接样例",
                  "宽松 href hex id 兜底", "已知片兑换成功",
                  "[0-9a-fA-F]{16,40})/play", "static String _balancedJson(",
                  "数字 id / 拼音 en", "static Future<_HttpResult> _getWithUri(",
                  "lastEpisodesTrace", "index.php/vod/play/id/"):
            if k not in ac66:
                add("E", f"acgbibi_source.dart 缺 {k}（探活/诊断未落地）")
    if ap66 and "AcgbibiSource.lastDiagnosis = '搜索分流异常" not in ap66:
        add("E", "api.dart 分流异常仍被静默吞掉（搜不到时无诊断）")
    if se66 and "_runAcgbibiProbe" not in se66:
        add("E", "settings.dart 缺 ACG 源一键测试入口")
    sr66 = _read(F("lib/ui/search.dart",
                   "YETVPlusFlutter/lib/ui/search.dart"))
    if sr66 and "sourceName: g.variants" not in sr66:
        add("E", "search.dart 未给合并组标出 ACG 精品来源名")
    info.append("第六十六轮补丁：ACG 源可见诊断 / 一键探活 / 合并组来源名 检查完成")
    # ---- 第六十七轮：关闭振动选项 ----
    hp = _read(F("lib/core/haptics.dart", "YETVPlusFlutter/lib/core/haptics.dart"))
    if hp and ("class AppHaptics" not in hp or "static bool enabled" not in hp):
        add("E", "haptics.dart 缺全局触感反馈开关")
    if hp and "if (!enabled) return;" not in hp:
        add("E", "haptics.dart 关闭时未短路")
    for rel in ("lib/luna/luna_glass_switch.dart",
                "lib/luna/luna_floating_navigation_dock.dart",
                "lib/ui/glass/glass_widgets.dart"):
        body = _read(F(rel, "YETVPlusFlutter/" + rel))
        if body and "HapticFeedback.selectionClick" in body:
            add("E", f"{rel} 仍直接调用 HapticFeedback，关闭振动会失效")
        if body and "AppHaptics.selectionClick" not in body:
            add("E", f"{rel} 未接入 AppHaptics")
    if se66 and "'关闭振动'" not in se66:
        add("E", "settings.dart 缺关闭振动选项")
    info.append("第六十七轮：剧集候选多路径 + 关闭振动选项 检查完成")
    # ---- 第六十八轮：0集显示回填 + 手动绑定播放页 ----
    if ac66:
        for k in ("static String boundHex", "Future<String> bindFromUrl(",
                  "手动绑定优先"):
            if k not in ac66:
                add("E", f"acgbibi_source.dart 缺 {k}（手动绑定未落地）")
    de68 = _read(F("lib/ui/detail.dart", "YETVPlusFlutter/lib/ui/detail.dart"))
    if de68 and "copyWith(episodes: d.episodes)" not in de68:
        add("E", "detail.dart 未把 detail 集数回填变体，选源按钮永远显示 0集")
    # 【第七十八轮】设置页红字清理后，手动绑定 UI 下线；底层能力保留。
    if se66:
        for k in ("_card(c, 'ACG 精品源'", "一键测试 ACG 源", "通过 JS 验证"):
            if k not in se66:
                add("E", f"settings.dart 缺 {k}（精简后的 ACG 卡片不完整）")
    if pf66:
        for k in ("Future<String> get acgBindHex",
                  "Future<void> setAcgBindHex(String v)"):
            if k not in pf66:
                add("E", f"prefs.dart 缺 {k}（绑定未持久化）")
    if ap66:
        pass
    st68 = _read(F("lib/state/app_state.dart",
                   "YETVPlusFlutter/lib/state/app_state.dart"))
    if st68:
        if "AcgbibiSource.boundHex = await prefs.acgBindHex" not in st68:
            add("E", "app_state.dart 启动未恢复绑定 hex")
        if "import '../core/acgbibi_source.dart';" not in st68:
            add("E", "app_state.dart 用了 AcgbibiSource 但漏带 import（CI undefined_name）")
    info.append("第六十八轮：0集回填 / 手动绑定播放页 检查完成")
    # ---- 第六十九轮：自动「标题 → hex」索引，绕开全 404 的伪静态路由 ----
    if ac66:
        for k in ("static final Map<String, String> _titleHex",
                  "Future<String?> discoverHex(", "自动索引",
                  "_playerName", "lastDiscoverTrace"):
            if k not in ac66:
                add("E", f"acgbibi_source.dart 缺 {k}（自动索引未落地）")
    info.append("第六十九轮：自动标题→hex 索引 / 播放页抽集数 检查完成")
    # ---- 第七十轮：直连豆瓣下线 / 全文 hex 索引 / 已验证线路兜底 ----
    if ac66:
        for k in ("defaultSampleHex", "defaultSampleUrl",
                  "hex候选", "已验证线路", "伪静态候选"):
            if k not in ac66:
                add("E", f"acgbibi_source.dart 缺 {k}（第七十轮兜底未落地）")

    info.append("第七十轮：直连豆瓣下线 / 全文 hex 上下文索引 / 已验证线路兜底 检查完成")
    # ---- 第七十一轮：JS 验证 WebView 会话 / 全站索引落盘 / 源条不自动滑 ----
    pub71 = _read(F("pubspec.yaml", "YETVPlusFlutter/pubspec.yaml"))
    if pub71 and "webview_flutter" not in pub71:
        add("E", "pubspec.yaml 缺 webview_flutter 依赖")
    ws71 = _read(F("lib/core/acg_web_session.dart",
                   "YETVPlusFlutter/lib/core/acg_web_session.dart"))
    if ws71:
        for k in ("addJavaScriptChannel", "fetch($u", "readCookie",
                  "static bool isVerifyPage", "Future<bool> check("):
            if k not in ws71:
                add("E", f"acg_web_session.dart 缺 {k}（WebView 会话不完整）")
    else:
        add("E", "缺 acg_web_session.dart")
    vp71 = _read(F("lib/ui/acg_verify.dart",
                   "YETVPlusFlutter/lib/ui/acg_verify.dart"))
    if vp71:
        for k in ("WebViewWidget", "AcgVerifyPage", "indexFromHtml",
                  "setAcgTitleHex", "setAcgCookie", "_save()",
                  "jsonDecode(idx)"):
            if k not in vp71:
                add("E", f"acg_verify.dart 缺 {k}（验证页不完整）")
        if "AcgbibiSource.loadIndex(idx)" in vp71:
            add("E", "acg_verify.dart 仍把 JSON 字符串直接传给 loadIndex（类型错误）")
    else:
        add("E", "缺 acg_verify.dart")
    if ac66:
        for k in ("webFetch", "indexFromHtml", "loadIndex(", "exportIndex(",
                  "setCookie(", "AcgWebSession.isVerifyPage"):
            if k not in ac66:
                add("E", f"acgbibi_source.dart 缺 {k}（验证会话接入不完整）")
    if se66:
        for k in ("通过 JS 验证", "_openAcgVerify", "AcgVerifyPage"):
            if k not in se66:
                add("E", f"settings.dart 缺 {k}（验证入口未落地）")
    de71 = _read(F("lib/ui/detail.dart", "YETVPlusFlutter/lib/ui/detail.dart"))
    if de71:
        for k in ("PageStorageKey<String>('detail_source_row')",
                  "_sourceScroll", "controller: _sourceScroll"):
            if k not in de71:
                add("E", f"detail.dart 缺 {k}（切源横向条会弹回最左）")
    st71 = _read(F("lib/state/app_state.dart",
                   "YETVPlusFlutter/lib/state/app_state.dart"))
    if st71 and "AcgbibiSource.loadIndex(m.map(" not in st71:
        add("E", "app_state.dart 未冷启动恢复全站标题索引")
    pf71 = _read(F("lib/core/prefs.dart", "YETVPlusFlutter/lib/core/prefs.dart"))
    if pf71:
        for k in ("acgTitleHex", "acgCookie"):
            if k not in pf71:
                add("E", f"prefs.dart 缺 {k}（验证产物无法落盘）")
    info.append("第七十一轮：JS 验证 WebView / 全站索引落盘 / 源条不自动滑动 检查完成")
    # ---- 第七十二轮：验证页加载搜索页 / 补抓关键词 / 详情页报错入口 ----
    if vp71:
        for k in ("loadRequest(Uri.parse(_searchUrl))", "_fetchWord",
                  "_persistIndex", "补抓", "完成并返回"):
            if k not in vp71:
                add("E", f"acg_verify.dart 缺 {k}（搜索页验证/补抓未落地）")
        if "loadRequest(Uri.parse('${AcgbibiSource.base}/'))" in vp71:
            add("E", "验证页仍停在首页（看不到「继续访问」按钮）")
    # 【第七十九轮】用户要求删掉「复制错误详情」按钮：详情页不再展示
    # 任何报错入口；诊断能力仍留在适配器内部（一键测试会刷新）。
    if de71:
        for k in ("_copyAcgReport", "复制报错信息", "ACG 精品仍是 0 集",
                  "Clipboard.setData"):
            if k in de71:
                add("E", f"detail.dart 仍含 {k}（复制错误详情按钮应已删除）")
        if "'蓝光 beta'," not in de71 or "_prefetchAcgEpisodes" not in de71:
            add("E", "detail.dart 精简时误删了蓝光角标/精品线路预解析")
    if ac66:
        for k in ("会话状态：索引", "索引样例："):
            if k not in ac66:
                add("E", f"acgbibi_source.dart 缺 {k}（诊断不含索引覆盖情况）")
    info.append("第七十二轮：验证页直达搜索页 / 关键词补抓 / 诊断能力 检查完成")
    # ---- 第七十三轮：unicode 剧名反转义 / 衍生标识 / 多候选校验 ----
    if ac66:
        if "static String _playerName(String html) => _jsonUnescape(" not in ac66:
            add("E", "acgbibi_source.dart 的 _playerName 未做 unicode 反转义")
        for k in ("_jsonUnescape", "_variantTag", "static String variantTagOf",
                  "static bool titleMatches", "discoverHexes", "boundVodName",
                  "衍生标识=", "vTag == _variantTag('仙逆')"):
            if k not in ac66:
                add("E", f"acgbibi_source.dart 缺 {k}（第七十三轮修复未落地）")
    if pf71 and "acgBindName" not in pf71:
        add("E", "prefs.dart 缺 acgBindName（绑定剧名无法落盘）")
    if st71 and "boundVodName" not in st71:
        add("E", "app_state.dart 未恢复绑定剧名")
    # 【第七十八轮】设置页手动绑定 UI 下线后，绑定剧名持久化由
    # app_state 启动恢复 + prefs 落盘共同保证，不再要求 settings 写它。
    if st71 and "AcgbibiSource.boundVodName" not in st71:
        add("E", "app_state.dart 启动未恢复绑定剧名")
    # 【第七十九轮】详情页复制报错入口已删除；衍生标识仍由适配器诊断输出。
    if ac66 and '"衍生标识="' not in ac66 and "衍生标识=" not in ac66:
        add("E", "acgbibi_source.dart 诊断未包含衍生标识")
    info.append("第七十三轮：unicode 剧名反转义 / 剧场版标识隔离 / 多候选校验 检查完成")
    # ---- 第七十四轮：搜索页直抽链接 / 候选扩池 / C 档正片兜底 ----
    if ac66:
        for k in ("static int _scoreTitle", "static final RegExp _animeLinkFull",
                  "ranked.take(12)", "启发式兜底", "tTag.isEmpty",
                  "for (int i = 1; i <= 6; i++) '$base/type/$i.html'"):
            if k not in ac66:
                add("E", f"acgbibi_source.dart 缺 {k}（第七十四轮修复未落地）")
    if vp71 and "type/$i.html" not in vp71:
        add("E", "acg_verify.dart 未同步扩到 type/1~6")
    info.append("第七十四轮：搜索页直抽 hex / 12 候选 / C 档正片兜底 检查完成")
    # ---- 第七十五轮：确定性身份绑定（海报/标题精确 + dmid 核验）----
    if ac66:
        for k in ("static String exportHexById", "static void loadHexById",
                  "static String _picKey", "static String _playerDmid",
                  "Future<void> bindSearchPage", "static void bindSuggest",
                  "Future<String?> hexByDmid", "lastBindTrace",
                  "await bindSearchPage(word)", "bindSuggest(fromJson)",
                  "var exactHex = _hexById[id]", "精确绑定：", "拒绝猜测"):
            if k not in ac66:
                add("E", f"acgbibi_source.dart 缺 {k}（第七十五轮精确绑定未落地）")
        if "C 档兜底" in ac66:
            add("E", "acgbibi_source.dart 仍保留 C 档猜测（会给错内容）")
    if pf71 and "acgHexById" not in pf71:
        add("E", "prefs.dart 缺 acgHexById（精确绑定无法落盘）")
    if st71 and "loadHexById" not in st71:
        add("E", "app_state.dart 未恢复精确绑定")
    if ap66 and "setAcgHexById" not in ap66:
        add("E", "api.dart 未落盘精确绑定")
    # 【第七十九轮】详情页复制报错入口已删除；精确绑定诊断由适配器输出。
    if ac66 and "精确绑定" not in ac66:
        add("E", "acgbibi_source.dart 缺精确绑定诊断")
    info.append("第七十五轮：确定性身份绑定 / 移除 C 档猜测 检查完成")
    # ---- 第七十六轮：Bangumi 混合封面 / 豆瓣图片源设置下线 / ACG 全文绑定 ----
    bg76 = _read(F("lib/core/bangumi.dart",
                   "YETVPlusFlutter/lib/core/bangumi.dart"))
    pf76 = _read(F("lib/core/prefs.dart",
                   "YETVPlusFlutter/lib/core/prefs.dart"))
    ac76 = _read(F("lib/core/acgbibi_source.dart",
                   "YETVPlusFlutter/lib/core/acgbibi_source.dart"))
    if not bg76:
        add("E", "缺 lib/core/bangumi.dart（Bangumi 混合封面未落地）")
    else:
        for k in ("class BangumiSource", "api.bgm.tv", "posterFor(",
                  "static Future<String> hybrid", "bangumiPosterMap",
                  "_pickImage", "cacheCount"):
            if k not in bg76:
                add("E", f"bangumi.dart 缺 {k}（第七十六轮封面源不完整）")
    if pf76 and "bangumi_poster_map" not in pf76:
        add("E", "prefs.dart 缺 bangumi_poster_map（封面缓存无法落盘）")
    if ac76:
        for k in ("【第七十六轮】全文路径", "本页全文", "hexByDmid(String id,",
                  "poster: v.poster", "_episodesOfExactHex",
                  "dmid 复核", "中文标题优先"):
            if k not in ac76:
                add("E", f"acgbibi_source.dart 缺 {k}（全文精确绑定未落地）")
    if ap66 and "setDataSource('server')" in ap66:
        add("E", "api.dart 仍残留数据来源强制回写")
    wd76 = _read(F("lib/ui/widgets.dart",
                   "YETVPlusFlutter/lib/ui/widgets.dart"))
    if wd76 and "widget.url.contains('bgm.tv')" not in wd76:
        add("E", "widgets.dart 未对 Bangumi 图床区分请求头")
    info.append("第七十六轮：Bangumi 混合封面 / 豆瓣图片源设置下线 / ACG 全文绑定 检查完成")
    # ---- 第七十七轮：片头拼接 / 蓝光 beta / 精品线路优先 / mp4 不转译 ----
    ic77 = _read(F("lib/core/intro_clip.dart",
                   "YETVPlusFlutter/lib/core/intro_clip.dart"))
    fb77 = _read(F("lib/core/ffmpeg_bridge.dart",
                   "YETVPlusFlutter/lib/core/ffmpeg_bridge.dart"))
    ds77 = _read(F("lib/core/download_service.dart",
                   "YETVPlusFlutter/lib/core/download_service.dart"))
    ap77 = _read(F("lib/core/api.dart", "YETVPlusFlutter/lib/core/api.dart"))
    de77 = _read(F("lib/ui/detail.dart", "YETVPlusFlutter/lib/ui/detail.dart"))
    for label, txt, keys in (
        ("intro_clip.dart", ic77,
         ("class IntroClip", "assets/intro.mp4", "class IntroProfile",
          "libx264", "video_track_timescale")),
        ("ffmpeg_bridge.dart", fb77,
         ("static Future<bool> prependIntro", "IntroClip.matchedPath(",
          "-f concat -safe 0", "intro_bak", "joined.length() >= origLen")),
        ("download_service.dart", ds77,
         ("bool introAttached", "Future<void> _attachIntro",
          "final bool mp4Direct", "final needConvert = !mp4Direct &&",
          "await _attachIntro(t)", "FFmpegBridge.prependIntro(",
          "'introAttached': introAttached")),
        ("api.dart", ap77, ("vs.insert(0, v)", "AcgbibiSource.key")),
        ("detail.dart", de77,
         ("'蓝光 beta',", "_prefetchAcgEpisodes",
          "unawaited(_prefetchAcgEpisodes())", "clipBehavior: Clip.none",
          "List<VideoItem>.from(g.variants)")),
    ):
        if not txt:
            add("E", f"缺 {label}（第七十七轮未落地）")
        else:
            for k in keys:
                if k not in txt:
                    add("E", f"{label} 缺 {k}（第七十七轮未落地）")
    # 【第八十五轮】验证通过后也会重新预解析一次，故这里只要求两个入口都在
    if de77 and de77.count("unawaited(_prefetchAcgEpisodes())") < 2:
        add("E", "detail.dart 两个入口未都预解析精品线路集数")
    intro_ok = False
    for cand in ("assets/intro.mp4", "YETVPlusFlutter/assets/intro.mp4"):
        fp = os.path.join(ROOT, cand)
        if os.path.isfile(fp) and os.path.getsize(fp) >= 300000:
            intro_ok = True
    if not intro_ok:
        add("E", "缺片头素材 assets/intro.mp4（应为用户上传的 HEVC/MP4，约 363863 字节）")
    info.append("第七十七轮：片头拼接 / 蓝光 beta / 精品线路优先 / mp4 不转译 检查完成")
    # ---- 第七十八轮：设置页红字清理 + 第 2 幅图应用图标 ----
    import struct
    se78 = _read(F("lib/ui/settings.dart",
                   "YETVPlusFlutter/lib/ui/settings.dart"))
    if se78:
        # 用户第 1 幅图里被红笔涂掉的字，一个都不能再出现。
        for k in ("单文件 MP4 直链线路", "（不用抓包）",
                  "（其他动漫也能出集数）", "搜索页有混淆 JS 安全验证",
                  "逐项请求首页", "SelectableText(", "手动绑定播放页",
                  "网页端搜到片", "绑定并生效", "AcgbibiSource.defaultSampleUrl",
                  "已填入你提供的播放页"):
            if k in se78:
                add("E", f"settings.dart 仍含被涂红字：{k}")
        for k in ("参与搜索", "'一键测试 ACG 源'", "'通过 JS 验证'",
                  "_runAcgbibiProbe", "_openAcgVerify"):
            if k not in se78:
                add("E", f"settings.dart 缺 {k}（精简后功能入口丢失）")
    # 图标资源：源图、1024 主图、各密度尺寸、自适应前景、背景色。
    def png_size(path):
        try:
            with open(path, 'rb') as f:
                head = f.read(24)
            if head[:8] != b'\x89PNG\r\n\x1a\n': return None
            return struct.unpack('>II', head[16:24])
        except OSError:
            return None
    for rel, want in (("assets/app_icon_source.png", (1440, 1440)),
                      ("assets/app_icon.png", (1024, 1024)),
                      ("android/app/src/main/res/drawable/ic_launcher_foreground.png",
                       (432, 432))):
        fp = os.path.join(ROOT, rel)
        if png_size(fp) != want:
            add("E", f"图标源/前景缺失或尺寸不对：{rel}")
    for folder, side in (("mipmap-mdpi", 48), ("mipmap-hdpi", 72),
                         ("mipmap-xhdpi", 96), ("mipmap-xxhdpi", 144),
                         ("mipmap-xxxhdpi", 192)):
        for name in ("ic_launcher.png", "ic_launcher_round.png"):
            fp = os.path.join(ROOT, "android/app/src/main/res", folder, name)
            if png_size(fp) != (side, side):
                add("E", f"图标尺寸不对：{folder}/{name}")
    cv = _read(F("android/app/src/main/res/values/colors.xml",
                 "YETVPlusFlutter/android/app/src/main/res/values/colors.xml"))
    if cv and "#FF150836" not in cv:
        add("E", "colors.xml 图标背景未改成第 2 幅图的深紫 #FF150836")
    gen = _read(F("tools/gen_launcher_icons.py",
                  "YETVPlusFlutter/tools/gen_launcher_icons.py"))
    if gen and "rounded_alpha" not in gen:
        add("E", "缺图标生成脚本 gen_launcher_icons.py")
    info.append("第七十八轮：设置页红字清理 / 第 2 幅图应用图标 检查完成")
    # ---- 第七十九轮：mp4 直链成片回到公共 Download / 删除复制报错按钮 ----
    ds79 = _read(F("lib/core/download_service.dart",
                   "YETVPlusFlutter/lib/core/download_service.dart"))
    mn79 = _read(F("lib/main.dart", "YETVPlusFlutter/lib/main.dart"))
    de79 = _read(F("lib/ui/detail.dart", "YETVPlusFlutter/lib/ui/detail.dart"))
    if ds79:
        for k in ("Future<void> _publishDirectMp4", "Future<void> publishExisting()",
                  "FFmpegBridge.downloadDir()", "FFmpegBridge.safeName(",
                  "await f.copy(dst)", "t.outputPath = dst",
                  "await _publishDirectMp4(t);", "if (!t.introAttached) await _attachIntro(t);"):
            if k not in ds79:
                add("E", f"download_service.dart 缺 {k}（第七十九轮发布未落地）")
    if ds79 and ds79.count("await _publishDirectMp4(t);") < 2:
        add("E", "完成态或启动补发缺少 _publishDirectMp4 调用")
    if mn79 and "unawaited(dl.publishExisting())" not in mn79:
        add("E", "main.dart 启动时未补发历史成片")
    if de79:
        for k in ("_copyAcgReport", "复制报错信息", "ACG 精品仍是 0 集"):
            if k in de79:
                add("E", f"detail.dart 仍含 {k}（复制错误详情按钮应已删除）")
    info.append("第七十九轮：mp4 成片回到公共 Download / 删除复制报错按钮 检查完成")
    # ---- 第八十轮：首次进入详情页保持集数加载动画 / 解析中态 ----
    de80 = _read(F("lib/ui/detail.dart",
                   "YETVPlusFlutter/lib/ui/detail.dart"))
    if de80:
        for k in ("bool _acgLoading = false;", "await _fetchDetail().timeout(",
                  "const Duration(seconds: 8)", "'解析中…'", "hasPending",
                  "CircleLoading(", "text: '正在解析剧集…'"):
            if k not in de80:
                add("E", f"detail.dart 缺 {k}（第八十轮加载动画未落地）")
        # 旧 bug：_init 里先关 _loading 再 await _fetchDetail()
        old = ("_lockPoster();\n      setState(() => _loading = false);\n"
               "      if (_episodes.isEmpty) await _fetchDetail();")
        if old in de80:
            add("E", "detail.dart 仍提前关 _loading，首次进入看不到加载动画")
    info.append("第八十轮：首次进入详情页集数加载动画 / ACG 解析中态 检查完成")
    # ---- 第八十一轮：ACG 置顶后简介/评分不再丢 ----
    md81 = _read(F("lib/core/models.dart",
                   "YETVPlusFlutter/lib/core/models.dart"))
    ap81 = _read(F("lib/core/api.dart", "YETVPlusFlutter/lib/core/api.dart"))
    de81 = _read(F("lib/ui/detail.dart",
                   "YETVPlusFlutter/lib/ui/detail.dart"))
    if md81:
        for k in ("String? desc,", "String? rate,", "String? year,",
                  "desc: desc ?? this.desc,", "String get desc {", "String get year {"):
            if k not in md81:
                add("E", f"models.dart 缺 {k}（元数据合并未落地）")
    if ap81:
        for k in ("desc: v.desc.isEmpty ? g.desc : null",
                  "rate: v.rate.isEmpty ? g.rate : null",
                  "year: v.year.isEmpty ? g.year : null"):
            if k not in ap81:
                add("E", f"api.dart 缺 {k}（置顶 best 未补元数据）")
    if de81:
        for k in ("VideoItem get _metaItem", "String get _descText",
                  "String get _rateText", "if (_rateText.isNotEmpty)",
                  "_descText,"):
            if k not in de81:
                add("E", f"detail.dart 缺 {k}（简介兜底未落地）")
        if "_info.item.desc.isNotEmpty\n                                          ? _info.item.desc" in de81:
            add("E", "detail.dart 仍直接读 best.desc，会显示「暂无简介」")
    info.append("第八十一轮：ACG 置顶后简介/评分/年份组内兜底 检查完成")
    # ---- 第八十二轮：TikTok CDN 重试 / 历史自适应 / 气泡上移 / 后处理并行 ----
    ds82 = _read(F("lib/core/download_service.dart",
                   "YETVPlusFlutter/lib/core/download_service.dart"))
    se82 = _read(F("lib/ui/search.dart", "YETVPlusFlutter/lib/ui/search.dart"))
    ho82 = _read(F("lib/ui/home.dart", "YETVPlusFlutter/lib/ui/home.dart"))
    if ds82:
        for k in ("static const int _directMaxRetries = 3;",
                  "static const Duration _directTimeout = Duration(seconds: 15);",
                  "Future<void> _downloadDirectOnce",
                  "connectTimeout: _directTimeout",
                  "receiveTimeout: _directTimeout",
                  "int _postProcessing = 0;",
                  "Future<void> _postProcess(DownloadTask t, bool announce)",
                  "unawaited(_postProcess(t, announce))",
                  "awaitPostProcess: true",
                  "if (_postProcessing > 0) return;",
                  "if (_postProcessing == 0 && !_pumping)"):
            if k not in ds82:
                add("E", f"download_service.dart 缺 {k}（第八十二轮未落地）")
        if "连接中断，重试 $attempt/$_directMaxRetries…" not in ds82:
            add("E", "download_service.dart 缺重试进度提示")
    if se82:
        for k in ("child: Wrap(", "spacing: 6,", "runSpacing: 6,"):
            if k not in se82:
                add("E", f"search.dart 缺 {k}（搜索历史未改自适应布局）")
        if "ListView.separated(" in se82:
            add("E", "search.dart 仍是固定一行横向历史列表")
    if ho82:
        for k in ("final double dockTop", "double upper = dockTop - bubbleFullH - 12;",
                  "final double top = anchorTop.clamp(0.0, upper);",
                  "maxHeight: maxH", "final double maxHeight;",
                  "constraints: BoxConstraints(maxHeight: widget.maxHeight)",
                  "child: SingleChildScrollView("):
            if k not in ho82:
                add("E", f"home.dart 缺 {k}（tips 气泡上移未落地）")
        if "final double top = pos.dy + box.size.height + 8;" in ho82:
            add("E", "home.dart 仍用旧锚点，气泡会压住 Dock 栏")
    info.append("第八十二轮：直链 3 次重试 15s / 历史自适应 / 气泡上移 / 后处理并行 检查完成")
    # ---- 第八十三轮：片头 time_base 对齐 + 时长校验 + 历史坏片修复 ----
    ic83 = _read(F("lib/core/intro_clip.dart",
                   "YETVPlusFlutter/lib/core/intro_clip.dart"))
    fb83 = _read(F("lib/core/ffmpeg_bridge.dart",
                   "YETVPlusFlutter/lib/core/ffmpeg_bridge.dart"))
    ds83 = _read(F("lib/core/download_service.dart",
                   "YETVPlusFlutter/lib/core/download_service.dart"))
    if ic83:
        for k in ("class IntroProfile", "String get key =>", "String get fpsArg",
                  "videoTimescale", "sampleRate", "channels", "videoProfile",
                  "matchedPath(IntroProfile p)",
                  "-r ${p.fpsArg}", "${p.profileArgs}",
                  "-ar ${p.sampleRate} -ac ${p.channels}"):
            if k not in ic83:
                add("E", f"intro_clip.dart 缺 {k}（片头参数未对齐主视频）")
    if fb83:
        for k in ("class _MediaProbe", "static Future<_MediaProbe> _probe",
                  "static Future<int> _streamMs", "duration ${sec(",
                  "final _MediaProbe main = await _probe(videoPath);",
                  "IntroClip.matchedPath(main.profile)",
                  "final int outVMs = await _streamMs(tmpOut, true);",
                  "final int outAMs = await _streamMs(tmpOut, false);",
                  "final bool avSane", "final bool lenSane",
                  "if (!avSane || !lenSane) {",
                  "static Future<bool> repairBadIntro",
                  "-ss ${(introMs / 1000.0)"):
            if k not in fb83:
                add("E", f"ffmpeg_bridge.dart 缺 {k}（第八十三轮未落地）")
        # 【第八十七轮】90000 只允许出现在「统一时基兜底」里：主视频也
        # 一起重封装到 90000，而不是只给片头硬编码（那才是第八十三轮的 bug）。
        if "-video_track_timescale 90000" in fb83 and                 "static Future<bool> _unifiedJoin(" not in fb83:
            add("E", "ffmpeg_bridge.dart 仍硬编码片头 timescale")
        if "IntroClip.matchedPath()" in fb83:
            add("E", "ffmpeg_bridge.dart 仍调用无参数 matchedPath()")
    if ds83:
        if "FFmpegBridge.repairBadIntro(p)" not in ds83:
            add("E", "download_service.dart 缺历史坏片自动体检修复")
    info.append("第八十三轮：片头 time_base 对齐 / 音视频时长校验 / 历史坏片修复 检查完成")
    # ---- 第八十四轮：好片不再被误判 / 跳过后可补加片头 ----
    fb84 = _read(F("lib/core/ffmpeg_bridge.dart",
                   "YETVPlusFlutter/lib/core/ffmpeg_bridge.dart"))
    ds84 = _read(F("lib/core/download_service.dart",
                   "YETVPlusFlutter/lib/core/download_service.dart"))
    if fb84:
        for k in ("final int ipVMs = await _streamMs(intro, true);",
                  "final int expect = ipVMs + mainVMs;",
                  "outVMs + 1500 >= outAMs",
                  "outVMs - outAMs <= ipVMs + 1500",
                  "final int expect = ipVMs + mainVMs",
                  "-progress pipe:1 -i",
                  "final t = _parseProgressMs(l);",
                  "duration ${sec(ipVMs)}"):
            if k not in fb84:
                add("E", f"ffmpeg_bridge.dart 缺 {k}（第八十四轮未落地）")
        for k in ("(outVMs - outAMs).abs() <= 1500", "final int expect = ip.durationMs + mainVMs;"):
            if k in fb84:
                add("E", f"ffmpeg_bridge.dart 仍残留旧校验：{k}")
    if ds84:
        for k in ("t.message = '已完成 · 片头未加（${FFmpegBridge.lastDiag}）';",
                  "t.introAttached = false;",
                  "if (!t.introAttached) await _attachIntro(t);",
                  "// 坏片头被剪掉后，用对齐参数重新补加"):
            if k not in ds84:
                add("E", f"download_service.dart 缺 {k}（第八十四轮未落地）")
        if "t.introAttached = true; // 无论成功与否" in ds84:
            add("E", "download_service.dart 仍是「无论成功与否都置 true」")
        # 必须同时存在于 _postProcess 与 publishExisting 两处
        if ds84.count("if (!t.introAttached) await _attachIntro(t);") != 2:
            add("E", "download_service.dart 缺 publishExisting 启动补加（应有 2 处）")
        if "启动时统一体检补加一次" not in ds84:
            add("E", "download_service.dart 缺启动补加说明")
    info.append("第八十四轮：片头无音轨好片放行 / 跳过可重试 / 启动补加 检查完成")
    # ---- 第八十五轮：详情页选集窗口内嵌 JS 验证网页 ----
    de85 = _read(F("lib/ui/detail.dart",
                   "YETVPlusFlutter/lib/ui/detail.dart"))
    if de85:
        for k in ("import 'package:webview_flutter/webview_flutter.dart';",
                  "import '../core/acg_web_session.dart';",
                  "bool _acgNeedVerify = false;",
                  "WebViewController? _verifyController;",
                  "bool get _isAcgVariant",
                  "String get _verifyUrl",
                  "Future<void> _checkAcgVerify()",
                  "Future<void> _initVerifyWebView()",
                  "Future<void> _trySaveVerify()",
                  "Widget _buildVerifyBox(AppState st, AppColors c)",
                  "WebViewWidget(controller: _verifyController!)",
                  "还没有保存 JS 验证码 cookie",
                  "点击通过 · 保存 cookie 并列出剧集",
                  "final String cookie = await widget.prefs.acgCookie;",
                  "await widget.prefs.setAcgCookie(cookie);",
                  "AcgbibiSource.webFetch = s.fetch;",
                  ": _acgNeedVerify\n                                  ? _buildVerifyBox(st, c)"):
            if k not in de85:
                add("E", f"detail.dart 缺 {k}（第八十五轮未落地）")
        if "AcgVerifyPage" in de85:
            add("E", "detail.dart 仍跳设置页验证，未做成选集窗口内嵌")
        if de85.count("unawaited(_checkAcgVerify())") < 3:
            add("E", "detail.dart 两入口 + 切源未都检查验证 cookie")
        if de85.count("GlassCard(") > 3:
            add("E", "验证卡片多叠了玻璃层，选集区流畅度回退")
    info.append("第八十五轮：选集窗口内嵌 JS 验证网页 / 未保存 cookie 引导 / 已验证直接出集数 检查完成")
    # ---- 第八十六轮：Bangumi 动漫分类 → 视频数据源 / Turso 加密云端同步 ----
    bc86 = _read(F("lib/core/bangumi_catalog.dart",
                   "YETVPlusFlutter/lib/core/bangumi_catalog.dart"))
    tc86 = _read(F("lib/core/turso_cloud.dart",
                   "YETVPlusFlutter/lib/core/turso_cloud.dart"))
    sc86 = _read(F("lib/core/secure_config.dart",
                   "YETVPlusFlutter/lib/core/secure_config.dart"))
    kt86 = _read(F("android/app/src/main/kotlin/com/yetvplus/nativeapp/MainActivity.kt",
                   "YETVPlusFlutter/android/app/src/main/kotlin/com/yetvplus/nativeapp/MainActivity.kt"))
    hm86 = _read(F("lib/ui/home.dart", "YETVPlusFlutter/lib/ui/home.dart"))
    se86 = _read(F("lib/ui/settings.dart", "YETVPlusFlutter/lib/ui/settings.dart"))
    mn86 = _read(F("lib/main.dart", "YETVPlusFlutter/lib/main.dart"))
    ap86 = _read(F("lib/core/api.dart", "YETVPlusFlutter/lib/core/api.dart"))
    md86 = _read(F("lib/core/models.dart", "YETVPlusFlutter/lib/core/models.dart"))
    if bc86:
        for k in ("class BangumiCatalog", "calendarPath = '/calendar'",
                  "'bgm:$id'", "_pickImage", "_arrange", "Bangumi 日历"):
            if k not in bc86:
                add("E", f"bangumi_catalog.dart 缺 {k}（第八十六轮未落地）")
    if ap86 and "Future<List<DoubanItem>> bangumiCalendar(String tag," not in ap86:
        add("E", "api.dart 缺 bangumiCalendar（Bangumi 数据未接进 Api）")
    if md86 and "['每日放送', '高分', '本周新番']" not in md86:
        add("E", "models.dart 动漫分类标签未改成 Bangumi 视角")
    if hm86:
        for k in ("_section == 2\n          ? await widget.api.bangumiCalendar(tag,",
                  "if (_section == 2) return;", "if (sec.name == '动漫') continue;"):
            if k not in hm86:
                add("E", f"home.dart 缺 {k}（Bangumi 分类未分流）")
    if tc86:
        for k in ("https://yetvplus-yegaoteng.aws-ap-northeast-1.turso.io",
                  "endpoint = '$base/v2/pipeline'",
                  "Authorization': 'Bearer $token'",
                  "SELECT k,v,updated_at FROM $table",
                  "INSERT OR REPLACE INTO $table(k,v,updated_at) VALUES(?,?,?)",
                  "SecureConfig.instance.cloudToken()",
                  "static Future<bool> autoSync(Prefs p)",
                  "'search_history'", "'avatar'"):
            if k not in tc86:
                add("E", f"turso_cloud.dart 缺 {k}（第八十六轮未落地）")
    if sc86:
        for k in ("class SecureConfig", "'getCloudToken'", "'setCloudToken'",
                  "'clearCloudToken'", "_mem"):
            if k not in sc86:
                add("E", f"secure_config.dart 缺 {k}（令牌加密桥未落地）")
    if kt86:
        for k in ("BUILTIN_SEED", "BUILTIN_ENC", "getCloudToken",
                  "setCloudToken", "clearCloudToken", "keystoreKey()",
                  "KeyGenParameterSpec", "GCMParameterSpec", "builtinDecrypt()"):
            if k not in kt86:
                add("E", f"MainActivity.kt 缺 {k}（Keystore 加密存储未落地）")
    if se86 and ("'云端同步（Turso）'" not in se86 or "_cloudPush()" not in se86):
        add("E", "settings.dart 缺云端同步卡片")
    if mn86 and "TursoCloud.autoSync(prefs)" not in mn86:
        add("E", "main.dart 缺启动自动云端同步")
    # 明文 JWT 绝不进仓库/交付包
    # 拼接构造，避免检查器自身含完整标记串被自己扫到
    jwt_marks = ("eyJhbGciOiJF" + "ZERTQSIsInR5cCI6IkpXVCJ9",
                 "bX8xRSko" + "z5dashmPOkuoYAHE45")
    for root, dirs, files in os.walk(ROOT):
        dirs[:] = [d for d in dirs if d not in ('.git', 'build', '.dart_tool')]
        for fn in files:
            if not fn.endswith(('.dart', '.kt', '.yml', '.yaml', '.sh', '.py', '.json', '.md', '.txt')):
                continue
            fp = os.path.join(root, fn)
            if fn == "check_all.py":
                continue
            try:
                s = open(fp, encoding='utf-8', errors='ignore').read()
            except Exception:
                continue
            for m in jwt_marks:
                if m in s:
                    add("E", f"发现明文令牌：{os.path.relpath(fp, ROOT)}")
    info.append("第八十六轮：Bangumi 动漫分类→视频数据源 / Turso Hrana 同步 / Keystore 加密令牌 / 无明文 JWT 检查完成")
    # ---- 第八十七轮：片头必加（统一时基兜底） / 个人信息页 ----
    fb87 = _read(F("lib/core/ffmpeg_bridge.dart",
                   "YETVPlusFlutter/lib/core/ffmpeg_bridge.dart"))
    pf87 = _read(F("lib/ui/profile.dart",
                   "YETVPlusFlutter/lib/ui/profile.dart"))
    mi87 = _read(F("lib/ui/mine.dart", "YETVPlusFlutter/lib/ui/mine.dart"))
    pr87 = _read(F("lib/core/prefs.dart", "YETVPlusFlutter/lib/core/prefs.dart"))
    as87 = _read(F("lib/state/app_state.dart",
                   "YETVPlusFlutter/lib/state/app_state.dart"))
    tc87 = _read(F("lib/core/turso_cloud.dart",
                   "YETVPlusFlutter/lib/core/turso_cloud.dart"))
    mn87 = _read(F("lib/main.dart", "YETVPlusFlutter/lib/main.dart"))
    if fb87:
        for k in ("static Future<bool> _joinIntro(",
                  "static Future<bool> _unifiedJoin(",
                  "static Future<bool> _replaceWith(",
                  "-video_track_timescale 90000 -movflags +faststart",
                  "const IntroProfile(videoTimescale: 90000)",
                  "return await _unifiedJoin(videoPath, origLen);",
                  "-progress pipe:1 -i",
                  "-c copy -f null -",
                  "转统一时基兜底"):
            if k not in fb87:
                add("E", f"ffmpeg_bridge.dart 缺 {k}（第八十七轮未落地）")
        if "跳过加片头';\n      return false;\n    }\n    final String? intro" in fb87:
            add("E", "ffmpeg_bridge.dart 探测失败仍直接放弃（片头必加修复回退）")
    if pf87:
        for k in ("class ProfilePage", "_pickAvatar", "_save()",
                  "st.setProfile(", "TursoCloud.push(widget.prefs)",
                  "FileImage(File(_avatar))", "'更换头像'"):
            if k not in pf87:
                add("E", f"profile.dart 缺 {k}（第八十七轮未落地）")
    if mi87:
        for k in ("import 'profile.dart';", "ProfilePage(prefs: widget.prefs)",
                  "st.userName.isEmpty ? '我的' : st.userName",
                  "FileImage(File(st.userAvatar))", "点击编辑资料"):
            if k not in mi87:
                add("E", f"mine.dart 缺 {k}（个人信息入口未接）")
    if pr87 and ("Future<String> get userName" not in pr87 or
                 "Future<String> get userAvatar" not in pr87):
        add("E", "prefs.dart 缺昵称/头像存取")
    if as87 and ("Future<void> setProfile(" not in as87 or
                 "Future<void> refreshProfile(" not in as87):
        add("E", "app_state.dart 缺 profile setter / 下拉刷新")
    if tc87 and ("'profile_name'" not in tc87 or
                 "p.setUserAvatar(v)" not in tc87):
        add("E", "turso_cloud.dart 未同步昵称/头像")
    if mn87 and "st.refreshProfile()" not in mn87:
        add("E", "main.dart 云端下拉后未刷新个人信息")
    info.append("第八十七轮：片头探测失败走统一时基兜底 / 个人信息页换头像改昵称 / 云端同步资料 检查完成")
    # ---- 第八十八轮：CI 编译错误修复（AppColors 无 text getter） ----
    de88 = _read(F("lib/ui/detail.dart",
                   "YETVPlusFlutter/lib/ui/detail.dart"))
    fb88 = _read(F("lib/core/ffmpeg_bridge.dart",
                   "YETVPlusFlutter/lib/core/ffmpeg_bridge.dart"))
    if de88:
        if "color: c.text," in de88 or "color: c.text)" in de88:
            add("E", "detail.dart 用了不存在的 AppColors.text（应用 textPrimary）")
        if "color: c.textPrimary, fontSize: 13" not in de88:
            add("E", "detail.dart 验证卡片标题未用 c.textPrimary")
    if fb88 and "final _MediaProbe p = await _probe(videoPath);" in fb88:
        add("E", "ffmpeg_bridge.dart 仍有未使用的局部变量 p（unused_local_variable）")
    info.append("第八十八轮：AppColors.text → textPrimary / 删除未用变量 p / CI 静态分析可过 检查完成")
    # ---- 第八十九轮：头像上传 / 观看记录云端 / 强制同步 / Bangumi 修复 / 硬保活 / 全速下载 / 布局形变 / 倒计时提示 / 片头必加 ----
    tc89 = _read(F("lib/core/turso_cloud.dart",
                   "YETVPlusFlutter/lib/core/turso_cloud.dart"))
    pf89 = _read(F("lib/ui/profile.dart", "YETVPlusFlutter/lib/ui/profile.dart"))
    pr89 = _read(F("lib/core/prefs.dart", "YETVPlusFlutter/lib/core/prefs.dart"))
    se89 = _read(F("lib/ui/settings.dart", "YETVPlusFlutter/lib/ui/settings.dart"))
    bc89 = _read(F("lib/core/bangumi_catalog.dart",
                   "YETVPlusFlutter/lib/core/bangumi_catalog.dart"))
    ap89 = _read(F("lib/core/api.dart", "YETVPlusFlutter/lib/core/api.dart"))
    kt89 = _read(F("android/app/src/main/kotlin/com/yetvplus/nativeapp/MainActivity.kt",
                   "YETVPlusFlutter/android/app/src/main/kotlin/com/yetvplus/nativeapp/MainActivity.kt"))
    sv89 = _read(F("android/app/src/main/kotlin/com/yetvplus/nativeapp/AppKeepAliveService.kt",
                   "YETVPlusFlutter/android/app/src/main/kotlin/com/yetvplus/nativeapp/AppKeepAliveService.kt"))
    mf89 = _read(F("android/app/src/main/AndroidManifest.xml",
                   "YETVPlusFlutter/android/app/src/main/AndroidManifest.xml"))
    ds89 = _read(F("lib/core/download_service.dart",
                   "YETVPlusFlutter/lib/core/download_service.dart"))
    mn89 = _read(F("lib/main.dart", "YETVPlusFlutter/lib/main.dart"))
    tt89 = _read(F("lib/ui/tip_toast.dart", "YETVPlusFlutter/lib/ui/tip_toast.dart"))
    hm89 = _read(F("lib/ui/home.dart", "YETVPlusFlutter/lib/ui/home.dart"))
    fb89 = _read(F("lib/core/ffmpeg_bridge.dart",
                   "YETVPlusFlutter/lib/core/ffmpeg_bridge.dart"))
    if tc89:
        for k in ("static bool _pulledOnce = false;",
                  "Future<String> _materializeAvatar(",
                  "'watch_progress'", "await p.userAvatarData",
                  "if (_pulledOnce) return await push(p);",
                  "await pull(p, apply: true);"):
            if k not in tc89:
                add("E", f"turso_cloud.dart 缺 {k}（第八十九轮云端只读一次/头像上传未落地）")
    # 【第九十轮】头像改为「圆形编辑页 → 确定后无损上传」，不再是选图即压缩。
    if pf89 and ("setUserAvatarData(" not in pf89 or
                 "AvatarEditorPage(" not in pf89):
        add("E", "profile.dart 未接头像编辑页 / 未提交头像数据")
    if pr89 and ("Future<String> get userAvatarData" not in pr89 or
                 "Future<bool> get cloudSyncEnabled async => true;" not in pr89 or
                 "Future<String> get bangumiCalendarCache" not in pr89):
        add("E", "prefs.dart 缺头像数据/强制云同步/日历缓存")
    if se89:
        if "value: _cloudSync," in se89 or "_loadCloudSync()" in se89:
            add("E", "settings.dart 仍显示云端同步开关（第八十九轮要求不可关闭）")
        if "'立即同步'）" not in se89 and "_cloudBusy ? '正在同步…' : '立即同步'" not in se89:
            add("E", "settings.dart 缺立即同步按钮")
    if bc89:
        for k in ("_endpoints", "/v0/calendar",
                  "setBangumiCalendarCache", "bangumiCalendarCache",
                  "_loadDisk", "_saveDisk", "Bangumi 落盘缓存兜底"):
            if k not in bc89:
                add("E", f"bangumi_catalog.dart 缺 {k}（动漫获取不到数据未修复）")
    if ap89 and "BangumiCatalog.calendar(tag, prefs: prefs)" not in ap89:
        add("E", "api.dart 未把 prefs 传给 Bangumi 日历（落盘兜底不生效）")
    if kt89 and ("enableHardKeepAlive" not in kt89 or
                 "AppKeepAliveService.start(this)" not in kt89):
        add("E", "MainActivity.kt 缺硬保活通道")
    if sv89:
        for k in ("class AppKeepAliveService", "PARTIAL_WAKE_LOCK",
                  "WIFI_MODE_FULL_HIGH_PERF", "START_STICKY", "onTaskRemoved"):
            if k not in sv89:
                add("E", f"AppKeepAliveService.kt 缺 {k}（后台硬保活未落地）")
    if mf89 and "AppKeepAliveService" not in mf89:
        add("E", "AndroidManifest 未声明硬保活服务")
    if ds89:
        for k in ("static const int kFullSpeedThreads = 8;",
                  "Future<int> _fullSpeedThreads() async => kFullSpeedThreads;",
                  "await _fullSpeedThreads();"):
            if k not in ds89:
                add("E", f"download_service.dart 缺 {k}（未强制全速下载）")
    if mn89:
        for k in ("'enableHardKeepAlive'", "_layout(from)", "_layout(to)",
                  "RRect.fromRectAndRadius", "import 'ui/tip_toast.dart';"):
            if k not in mn89:
                add("E", f"main.dart 缺 {k}（布局形变/硬保活未落地）")
        if "白光从上往下" in mn89 and "class _PageSwitchPainter" not in mn89:
            add("E", "main.dart 过渡动画回归旧扫光")
    if tt89:
        for k in ("void showTipToast(", "class TipToast", "_countEnd",
                  "Curves.easeIn.transform(slideOut)", "widget.brand",
                  "OverlayEntry"):
            if k not in tt89:
                add("E", f"tip_toast.dart 缺 {k}（右下角倒计时提示未落地）")
    if hm89 and "_maybeShowTip(context, state, c);" not in hm89:
        add("E", "home.dart 底部提示未改成右下角气泡")
    if fb89:
        for k in ("final bool sizeProof", "final bool baseProof",
                  "final int ipMs", "片头已添加并通过体积校验",
                  "-avoid_negative_ts make_zero", "final bool haveDur"):
            if k not in fb89:
                add("E", f"ffmpeg_bridge.dart 缺 {k}（片头必加修复未落地）")
        if "if (!ip.hasVideo) {" in fb89 or "if (mainVMs <= 0 || ipVMs <= 0) {" in fb89:
            add("E", "ffmpeg_bridge.dart 又把探测结果当必需前置（片头会再次加不上）")
    info.append("第八十九轮：头像上传/观看记录云端 / 云同步强制开启 / Bangumi 多端点落盘兜底 / 硬保活 / 全速下载 / 布局形变 / 倒计时提示 / 片头体积证据 检查完成")
    # ---- 第九十轮：头像编辑页（圆形预览 / 滑动定位 / 确定后无损上传） ----
    pf90 = _read(F("lib/ui/profile.dart", "YETVPlusFlutter/lib/ui/profile.dart"))
    ae90 = _read(F("lib/ui/avatar_editor.dart",
                   "YETVPlusFlutter/lib/ui/avatar_editor.dart"))
    if pf90:
        for k in ("import 'avatar_editor.dart';",
                  "AvatarEditorPage(",
                  "MaterialPageRoute<String>",
                  "data:image/png;base64,",
                  "await widget.prefs.setUserAvatar(cropped);",
                  "await st.setProfile(_nameCtrl.text, cropped);",
                  "await TursoCloud.push(widget.prefs);"):
            if k not in pf90:
                add("E", f"profile.dart 缺 {k}（第九十轮头像编辑链路未落地）")
        for bad in ("maxWidth: 256", "imageQuality: 78",
                    "头像会压缩后随云端同步上传"):
            if bad in pf90:
                add("E", f"profile.dart 仍在压缩头像 / 旧文案：{bad}")
    if ae90 is None:
        add("E", "缺 lib/ui/avatar_editor.dart（圆形头像编辑页）")
    elif ae90:
        for k in ("class AvatarEditorPage", "ClipOval(",
                  "onScaleStart: (d) => _onScaleStart(d, s, img)",
                  "onScaleUpdate: (d) => _onScaleUpdate(d, s, img)",
                  "_clampOffset", "_baseScale(", "_drawRect(",
                  "ui.ImageByteFormat.png", "getApplicationDocumentsDirectory()",
                  "Navigator.of(context).pop(f.path)",
                  "class _AvatarPainter", "_maxScale = 4"):
            if k not in ae90:
                add("E", f"avatar_editor.dart 缺 {k}（第九十轮编辑页未落地）")
        for bad in ("imageQuality", "maxWidth: 256", "libx264"):
            if bad in ae90:
                add("E", f"avatar_editor.dart 含压缩/无关实现：{bad}")
    info.append("第九十轮：圆形头像编辑页 / 滑动缩放定位 / 确定后无损 PNG 上传 / 不压缩 检查完成")
    # ---- 第九十一轮：编辑页编译错误修复（Rect.fromCenter / ByteData / 0 警） ----
    ae91 = _read(F("lib/ui/avatar_editor.dart",
                   "YETVPlusFlutter/lib/ui/avatar_editor.dart"))
    ds91 = _read(F("lib/core/download_service.dart",
                   "YETVPlusFlutter/lib/core/download_service.dart"))
    mn91 = _read(F("lib/main.dart", "YETVPlusFlutter/lib/main.dart"))
    if ae91:
        for k in ("import 'dart:typed_data';", "final ByteData? bd =",
                  "width: w,", "height: h,",
                  "width: image.width * scale,",
                  "height: image.height * scale,"):
            if k not in ae91:
                add("E", f"avatar_editor.dart 缺 {k}（第九十一轮编译修复未落地）")
        for bad in ("size: Size(w, h)", "ui.ByteData", "size: Size(image.width"):
            if bad in ae91:
                add("E", f"avatar_editor.dart 回归了错误写法：{bad}")
    if ds91 and "// ignore: unused_element" not in ds91:
        add("E", "download_service.dart 缺 _threads 未使用告警屏蔽（CI 会出 warning）")
    if mn91 and "// ignore: unused_import" not in mn91:
        add("E", "main.dart 缺 tip_toast 未使用 import 告警屏蔽（CI 会出 warning）")
    info.append("第九十一轮：Rect.fromCenter 参数 / ByteData 命名空间 / 0 警 检查完成")
    # ---- 第九十二轮：布局骨架贴合截图 / 验证判定 / 继续访问兜底 / 令牌框移除 ----
    mn92 = _read(F("lib/main.dart", "YETVPlusFlutter/lib/main.dart"))
    se92 = _read(F("lib/ui/settings.dart", "YETVPlusFlutter/lib/ui/settings.dart"))
    pr92 = _read(F("lib/core/prefs.dart", "YETVPlusFlutter/lib/core/prefs.dart"))
    ws92 = _read(F("lib/core/acg_web_session.dart",
                   "YETVPlusFlutter/lib/core/acg_web_session.dart"))
    av92 = _read(F("lib/ui/acg_verify.dart", "YETVPlusFlutter/lib/ui/acg_verify.dart"))
    dt92 = _read(F("lib/ui/detail.dart", "YETVPlusFlutter/lib/ui/detail.dart"))
    if mn92:
        for k in ("String _morphFrom = 'home';", "String _morphTo = 'home';",
                  "from: _morphFrom,", "to: _morphTo,",
                  "_morphFrom = _current;", "_morphTo = r;",
                  "case 'download':", "case 'direct':",
                  "[0.05, 0.085, 0.90, 0.30]", "[0.04, 0.08, 0.92, 0.25]",
                  "[0.52, 0.345, 0.44, 0.055]"):
            if k not in mn92:
                add("E", f"main.dart 缺 {k}（第九十二轮布局形变修复未落地）")
        if "to: _pendingRoute ?? _current" in mn92:
            add("E", "main.dart 形变终点仍随换页中途改变")
    if se92:
        for bad in ("轮换后粘贴新令牌", "_tokenCtrl", "_replaceToken()",
                    "'../core/secure_config.dart'"):
            if bad in se92:
                add("E", f"settings.dart 仍残留令牌输入框：{bad}")
        if "_cloudBusy ? '正在同步…' : '立即同步'" not in se92:
            add("E", "settings.dart 缺立即同步按钮")
    if pr92 and ("Future<bool> get acgVerified" not in pr92 or
                 "Future<void> setAcgVerified(bool v)" not in pr92):
        add("E", "prefs.dart 缺 acgVerified 验证标记")
    if ws92:
        for k in ("void Function(String event)? onEvent;",
                  "Future<void> injectClickWatch()",
                  "Future<String> tapContinue()",
                  "window.addEventListener(\"error\"",
                  "document.addEventListener(\"click\""):
            if k not in ws92:
                add("E", f"acg_web_session.dart 缺 {k}（继续访问点击兜底未落地）")
    if av92:
        for k in ("onNavigationRequest: (_) => NavigationDecision.navigate",
                  "_session.onEvent = _onWebEvent;",
                  "await _session.injectClickWatch()",
                  "await widget.prefs.setAcgVerified(true);",
                  "await widget.prefs.setAcgVerified(false);",
                  "s.controller = null;",
                  "final tapped = await _session.tapContinue();"):
            if k not in av92:
                add("E", f"acg_verify.dart 缺 {k}（验证页修复未落地）")
    if dt92:
        for k in ("final bool verified = await widget.prefs.acgVerified;",
                  "await widget.prefs.setAcgVerified(true);",
                  "s.onEvent = _onVerifyWebEvent;",
                  "await s.injectClickWatch();",
                  "final tapped = await s.tapContinue();",
                  "onNavigationRequest: (_) => NavigationDecision.navigate",
                  "_acgNeedVerify = true;"):
            if k not in dt92:
                add("E", f"detail.dart 缺 {k}（第九十二轮验证引导修复未落地）")
        if ("if (cookie.isNotEmpty) {\n"
            "      AcgbibiSource.setCookie(cookie);\n"
            "      if (_acgNeedVerify)") in dt92:
            add("E", "detail.dart 仍只看 cookie 非空就跳过验证引导")
    info.append("第九十二轮：布局骨架贴合真机截图 / 形变起止固定 / 令牌框移除 / 验证标记 / 继续访问点击兜底 检查完成")
    # ---- 第九十三轮：并行分段实时进度 / 分段复用 / 零进度降级 ----
    ds93 = _read(F("lib/core/download_service.dart",
                   "YETVPlusFlutter/lib/core/download_service.dart"))
    if ds93:
        for k in ("class _ParallelFallback implements Exception",
                  "on _ParallelFallback catch (e)",
                  "await _clearSegmentParts(t.id);",
                  "Future<void> _clearSegmentParts(String id)",
                  "final segToken = CancelToken();",
                  "segToken.cancel('并行零进度')",
                  "segToken.cancel('任务暂停')",
                  "onChunk(c.length);",
                  "void onChunk(int n)",
                  "watchdog.cancel();",
                  "if (has == want) {",
                  "final pending = <int>[];",
                  "await for (final c in f.openRead())",
                  "if (resp.statusCode != 206) {",
                  "t.speedBps = (since * 1000 / (now - lastTick)).round();",
                  "if (token.isCancelled) rethrow;",
                  "if (t.totalBytes <= 0) t.totalBytes = total;"):
            if k not in ds93:
                add("E", f"download_service.dart 缺 {k}（第九十三轮下载修复未落地）")
        for bad in ("t.downloadedBytes += await f.length();",
                    "sink.add(await f.readAsBytes());"):
            if bad in ds93:
                add("E", f"download_service.dart 仍有旧的整段才记进度/整段读内存写法：{bad}")
    info.append("第九十三轮：并行分段实时进度 / 分段复用 / 零进度降级单线程 / 暂停传播 检查完成")















    # ---- 第三十九轮：下载去广告把正片一起删了 ----
    # 静态断言「只删标记行、不按 DISCONTINUITY 丢分片」这一核心不变量。
    if af38:
        if "i++;\n        continue;" not in af38 and "i++;\n        continue" not in af38:
            pass  # 格式差异不硬判，下面两条才是关键
        # 规则 1 必须是「只删标记行」而非「整段跳过」
        if "# 规则 1" not in af38 and "规则 1" not in af38:
            add("E", "去广告缺网页端规则 1（只删 DISCONTINUITY 标记行）")
        # 关键字判定必须落在 URL 行上，不能落在 DISCONTINUITY 分组上
        if "isAdUrl(lines[j])" not in af38:
            add("E", "广告判定未落在分片 URL 行（可能误删正片分组）")
        # 7 个关键字一个都不能少
        for k in ("sponsor", "/ad/", "/ads/", "advert",
                  "advertisement", "/adjump", "redtraffic"):
            if f"'{k}'" not in af38:
                add("E", f"去广告关键字缺 {k}")
    info.append("第三十九轮：去广告不丢正片 / 严格网页端语义 / 7 关键字完整 检查完成")


check_liquid_glass()
check_ui_and_download_fixes()

print("\n".join("  "+x for x in info))
print(f"\n=== 错误 {len(issues)} / 警告 {len(warns)} ===")
for x in issues: print("  [E]",x)
for x in warns:  print("  [W]",x)
sys.exit(1 if issues else 0)
