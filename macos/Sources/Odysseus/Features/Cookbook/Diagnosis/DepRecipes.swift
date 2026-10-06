import Foundation
import OdysseusKit

/// Per-backend × per-model install recipes (web: static/js/cookbook-deps-recipes.js).
/// First match wins; each backend ends with its generic fallback.
struct DepRecipe: Sendable {
    let backend: String
    let label: String
    var match: @Sendable (String) -> Bool = { _ in true }
    let pip: [String]
    var docker: [String]? = nil

    func commands(docker useDocker: Bool) -> [String] { useDocker ? (docker ?? pip) : pip }

    static func forBackend(_ backend: String) -> [DepRecipe] { all.filter { $0.backend == backend } }

    static func pick(_ backend: String, model: String) -> DepRecipe? {
        let candidates = forBackend(backend)
        return candidates.first { $0.match(model) } ?? candidates.last
    }

    static let backends: Set<String> = Set(all.map(\.backend))

    /// Swaps a leading `python -m pip` for the server's venv python (web `_recipeRuntimeCommands`).
    static func runtime(_ commands: [String], python: String?) -> [String] {
        guard let python else { return commands }
        return commands.map {
            $0.replacingOccurrences(of: #"^python(?:3)?(\s+-m\s+pip\b)"#, with: DiagServer.quote(python) + "$1",
                                    options: .regularExpression)
        }
    }

    private static let metallib = #"MLX_METALLIB="$(python - <<'PY'\#nimport pathlib, sys\#ntry:\#n    import mlx\#nexcept Exception as exc:\#n    raise SystemExit(f"mlx Python package is required for mlx.metallib: {exc}")\#nroot = pathlib.Path(mlx.__file__).resolve().parent\#nfor name in ("lib/mlx.metallib", "mlx.metallib", "lib/default.metallib", "default.metallib"):\#n    path = root / name\#n    if path.exists():\#n        print(path)\#n        break\#nelse:\#n    raise SystemExit(f"No MLX metallib found under {root}")\#nPY\#n)"; mkdir -p "$HOME/.local/bin" && cp "$MLX_METALLIB" "$HOME/.local/bin/mlx.metallib" && cp "$MLX_METALLIB" "$HOME/.local/bin/default.metallib""#

    private static func bridge(_ product: String) -> [String] {
        let dir = #"BRIDGE_DIR="${ODYSSEUS_ROOT:-$PWD}/swift/odysseus-mlx-image-bridge"; "#
        return [
            "python -m pip install -U fastapi uvicorn python-multipart pillow huggingface_hub",
            dir + #"test -d "$BRIDGE_DIR" || { echo "Run this from an Odysseus checkout that includes swift/odysseus-mlx-image-bridge, or set ODYSSEUS_ROOT=/path/to/odysseus."; exit 1; }"#,
            dir + #"cd "$BRIDGE_DIR" && swift build -c release --product "# + product,
            dir + #"mkdir -p "$HOME/.local/bin" && cp "$BRIDGE_DIR/.build/release/\#(product)" "$HOME/.local/bin/\#(product)""#,
            metallib,
        ]
    }

    static let all: [DepRecipe] = [
        DepRecipe(backend: "vllm", label: "MiniMax M2 / M2.7",
                  match: { $0.range(of: #"minimax[-_]?m\s?2(\.7)?"#, options: [.regularExpression, .caseInsensitive]) != nil },
                  pip: ["uv pip install -U vllm --torch-backend auto"], docker: ["docker pull vllm/vllm-openai:latest"]),
        DepRecipe(backend: "vllm", label: "Any vLLM model",
                  pip: ["uv pip install -U vllm --torch-backend auto"], docker: ["docker pull vllm/vllm-openai:latest"]),
        DepRecipe(backend: "sglang", label: "Any SGLang model",
                  pip: [#"uv pip install -U "sglang[all]" --torch-backend auto"#], docker: ["docker pull lmsysorg/sglang:latest"]),
        DepRecipe(backend: "mlx_lm", label: "Any MLX model", pip: ["python -m pip install -U mlx-lm"]),
        DepRecipe(backend: "mflux", label: "mflux-compatible MLX image models",
                  pip: ["python -m pip install -U mflux fastapi uvicorn python-multipart"]),
        DepRecipe(backend: "boogu_image_mlx", label: "MLX image models (Boogu)",
                  pip: ["python -m pip install -U git+https://github.com/xocialize/boogu-image-mlx.git fastapi uvicorn python-multipart pillow"]),
        DepRecipe(backend: "mlx_vlm", label: "MLX image models (HiDream)",
                  pip: [#"python -m pip install -U fastapi uvicorn python-multipart mlx mlx-vlm "transformers>=4.57.0,<6.0" huggingface_hub safetensors numpy pillow tqdm sentencepiece hf_transfer"#]),
        DepRecipe(backend: "mlx_lama_swift", label: "MLX image editing (LaMa / MI-GAN)", pip: bridge("odysseus-mlx-inpaint")),
        DepRecipe(backend: "mlx_ddcolor_swift", label: "MLX image editing (DDColor)", pip: bridge("odysseus-mlx-colorize")),
        DepRecipe(backend: "diffusers", label: "Any Diffusers image model",
                  pip: [#"python -m pip install -U "diffusers[torch]" torchvision accelerate scipy python-multipart"#]),
        DepRecipe(backend: "krea_diffusers", label: "Latest Diffusers from Git",
                  pip: ["python -m pip install -U git+https://github.com/huggingface/diffusers.git torchvision accelerate scipy python-multipart"]),
        DepRecipe(backend: "sam_mask", label: "SAM object mask tools",
                  pip: ["python -m pip install -U torch torchvision transformers accelerate pillow"]),
        DepRecipe(backend: "llama_cpp", label: "Any GGUF model",
                  pip: [#"CMAKE_ARGS="-DGGML_CUDA=on" uv pip install -U "llama-cpp-python[server]""#],
                  docker: ["docker pull ghcr.io/ggml-org/llama.cpp:server-cuda"]),
    ]
}
