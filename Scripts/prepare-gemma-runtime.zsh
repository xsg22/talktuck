#!/bin/zsh
set -euo pipefail
cd "${0:A:h:h}"
root="$PWD"
out="$root/.vendor/llama-runtime"
app_bin="${TALKTUCK_GEMMA_APP_BIN:-}"

if [[ -x "$out/llama-server" && -f "$out/libggml.1.dylib" ]]; then
    exit 0
fi

brew_bin="$(command -v brew || true)"
if [[ -z "$brew_bin" ]]; then
    print -u2 "缺少本地 Gemma 推理引擎：未找到 Homebrew llama.cpp。可执行 brew install llama.cpp 后重试，或先准备 .vendor/llama-runtime。"
    exit 1
fi
llama_prefix="$("$brew_bin" --prefix llama.cpp 2>/dev/null || true)"
ggml_prefix="$("$brew_bin" --prefix ggml 2>/dev/null || true)"
openssl_prefix="$("$brew_bin" --prefix openssl@4 2>/dev/null || true)"
libomp_prefix="$("$brew_bin" --prefix libomp 2>/dev/null || true)"
for prefix in "$llama_prefix" "$ggml_prefix" "$openssl_prefix" "$libomp_prefix"; do
    if [[ -z "$prefix" || ! -d "$prefix" ]]; then
        print -u2 "缺少本地 Gemma 推理引擎依赖：请先执行 brew install llama.cpp（需要 ggml、openssl@4、libomp），再重新构建。"
        exit 1
    fi
done
[[ -x "$llama_prefix/bin/llama-server" ]] || { print -u2 "未找到 llama-server：$llama_prefix/bin/llama-server"; exit 1; }

stage="$(mktemp -d "${TMPDIR:-/tmp}/talktuck-llama.XXXXXX")"
trap 'rm -rf "$stage"' EXIT
cp "$llama_prefix/bin/llama-server" "$stage/llama-server"
for file in libllama-server-impl.dylib libllama-common.1.dylib libmtmd.1.dylib libllama.1.dylib; do
    cp -L "$llama_prefix/lib/$file" "$stage/$file"
done
for file in libggml.1.dylib libggml-base.1.dylib; do
    cp -L "$ggml_prefix/lib/$file" "$stage/$file"
done
for file in libssl.4.dylib libcrypto.4.dylib; do
    cp -L "$openssl_prefix/lib/$file" "$stage/$file"
done
cp -L "$libomp_prefix/lib/libomp.dylib" "$stage/libomp.dylib"

# ggml 官方构建把后端插件放在独立 libexec 目录；一并打包并改写成 bundle 内相对路径。
for file in "$ggml_prefix"/libexec/libggml-*.so; do
    [[ -f "$file" ]] || continue
    cp "$file" "$stage/$(basename "$file")"
done

chmod u+w "$stage"/*
for file in "$stage"/llama-server "$stage"/*.dylib "$stage"/*.so; do
    [[ -f "$file" ]] || continue
    deps="$(otool -L "$file" | tail -n +2 | awk '{print $1}')"
    for dep in ${(f)deps}; do
        case "$dep" in
            /opt/homebrew/*|@rpath/*)
                base="${dep:t}"
                if [[ -f "$stage/$base" ]]; then
                    install_name_tool -change "$dep" "@loader_path/$base" "$file" 2>/dev/null || true
                fi
                ;;
        esac
    done
    case "$file" in
        *.dylib) install_name_tool -id "@loader_path/${file:t}" "$file" 2>/dev/null || true ;;
    esac
done

# 去掉 libggml 编译期写死的 Homebrew libexec 路径，运行时由 GGML_BACKEND_PATH 指向 App 内引擎目录。
python3 - "$stage/libggml.1.dylib" <<'PY'
import re, sys
path = sys.argv[1]
data = open(path, "rb").read()
changed = False
for old in set(re.findall(rb"(?:/opt/homebrew|/usr/local|/Users)/[^\x00]*?/libexec", data)):
    replacement = b"/nonexistent/ggml"
    if len(replacement) < len(old):
        data = data.replace(old, replacement + b"\0" * (len(old) - len(replacement)))
        changed = True
if changed:
    open(path, "wb").write(data)
PY
# Homebrew 预编译瓶子的 minos 会跟随打包机系统（如 macOS 27），改回与 App 一致的 macOS 14，
# 避免安装包在旧系统上被判定为不兼容；实际链接错误由 engine-linkage 与运行期检查兜底。
for file in "$stage"/llama-server "$stage"/*.dylib "$stage"/*.so; do
    [[ -f "$file" ]] || continue
    tmp="$file.minos"
    if xcrun vtool -set-build-version macos 14.0 27.2 -output "$tmp" "$file" >/dev/null 2>&1; then
        mv "$tmp" "$file"
        chmod u+w "$file"
    else
        rm -f "$tmp"
    fi
done

if rg -a '/opt/homebrew/Cellar|/usr/local/Cellar' "$stage/libggml.1.dylib" >/dev/null; then
    print -u2 "Gemma 引擎后端路径清理失败。"
    exit 1
fi
if rg '/opt/homebrew|/Users/' <(for file in "$stage"/llama-server "$stage"/*.dylib "$stage"/*.so; do otool -L "$file" 2>/dev/null | tail -n +2; done) >/dev/null; then
    print -u2 "Gemma 推理引擎仍依赖本机 Homebrew 动态库，无法独立运行。"
    exit 1
fi

mkdir -p "$root/.vendor"
rm -rf "$out"
mv "$stage" "$out"
trap - EXIT
print "Gemma 推理引擎已准备：$out"