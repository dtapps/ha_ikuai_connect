# 环境变量优先级高于 .env：include 的赋值会覆盖环境值，先暂存一份
ifeq ($(origin GIT_REMOTE),environment)
    GIT_REMOTE_ENV := $(GIT_REMOTE)
endif

# 加载 .env 文件（如果存在）
ifneq (,$(wildcard ./.env))
    include .env
    export
endif

ifneq ($(GIT_REMOTE_ENV),)
    GIT_REMOTE := $(GIT_REMOTE_ENV)
endif

# 同步/推送目标远程，逗号分隔：GIT_REMOTE=origin,github
# 可通过 .env / 环境变量 / 命令行覆盖，未配置时默认 origin。
GIT_REMOTE ?= origin
export GIT_REMOTE

# ==================== 帮助 ====================

help: ## 显示所有可用目标
	@grep -hE '^[a-zA-Z0-9_-]+:.*?## .*$$' $(MAKEFILE_LIST) \
		| awk 'BEGIN {FS = ":.*?## "}; {printf "  \033[36m%-14s\033[0m %s\n", $$1, $$2}'

# ==================== 代码格式化 ====================

# Python 格式化（ruff 独立二进制，无需 venv/pip；已用官方脚本装到 ~/.local/bin）
# format-py: ## Python 格式化（ruff）
# 	"$$HOME/.local/bin/ruff" format .

# # JSON / Markdown / YAML 格式化（prettier，npx 自动拉取）
# format-web: ## JSON / Markdown / YAML 格式化（prettier）
# 	npx --yes prettier --write "**/*.{json,md,yaml,yml}"

# # TOML 格式化（taplo，npx 自动拉取）
# format-toml: ## TOML 格式化（taplo）
# 	npx --yes @taplo/cli format "**/*.toml"

# # 纯文本：去除行尾空白、确保文件以换行结尾
# format-txt: ## 纯文本去行尾空白 / 补末尾换行
# 	@find . -type f -name '*.txt' -not -path './.git/*' -not -path './.venv/*' -not -path './node_modules/*' -exec sh -c 'for f; do sed -i "" -e "s/[[:space:]]*$$//" "$$f"; last=$$(tail -c1 "$$f" | od -An -tx1 | tr -d " "); [ "$$last" = "0a" ] || printf "\n" >> "$$f"; done' _ {} +

# 格式化 YAML 文件
.PHONY: format-yaml
format-yaml:
	@bash scripts/format.sh yaml

# 格式化严格 JSON 文件（gojq）
.PHONY: format-json
format-json:
	@bash scripts/format.sh json

# 格式化 JSON5 文件（jsonfmt，保留注释 / 无引号 key / 尾逗号）
.PHONY: format-json5
format-json5:
	@bash scripts/format.sh json5

# 格式化 SQL 文件
.PHONY: format-sql
format-sql:
	@bash scripts/format.sh sql

# 格式化 Markdown 文件
.PHONY: format-markdown
format-markdown:
	@bash scripts/format.sh markdown

# 格式化 Dockerfile 文件
.PHONY: format-docker
format-docker:
	@bash scripts/format.sh docker

# 格式化 Shell 脚本
.PHONY: format-shell
format-shell:
	@bash scripts/format.sh shell

# 格式化/修复项目
.PHONY: format
format: fetch-scripts format-yaml format-json format-json5 format-sql format-markdown format-docker format-shell

# ==================== 测试 ====================

# 测试栈是 pytest-homeassistant-custom-component，会带入整个 Home Assistant。
# 依赖锁在 requirements_test.txt，CI 用的是同一个文件，本地和 CI 跑的是同一套。
PY := .venv/bin/python

test: .venv/.test-deps ## 跑测试（缺环境会自动装，首次约 3 分钟）
	$(PY) -m pytest -q $(PYTEST_ARGS)

# 只跑一部分：make test PYTEST_ARGS="tests/test_config_flow.py -k scan"
.venv/.test-deps: requirements_test.txt
	@echo "准备测试环境（首次会拉 Home Assistant，约 3 分钟）…"
	python3 -m venv .venv
	.venv/bin/pip install -q --upgrade pip
	.venv/bin/pip install -q -r requirements_test.txt
	@touch .venv/.test-deps

#####################
## 更新 / 拉取 / 推送 相关
#####################

# 只读取本地已缓存的远程引用，不执行 fetch；要刷新数据先 git fetch --all
# 描述优先读 git config remote.<名字>.description；未设置时从 URL 提取仓库所有者，并按远程名推断角色。
.PHONY: remote-status
remote-status: ## 列出各远程仓库相对当前分支的领先/落后（基于本地缓存）
	@{ \
		printf '%s|%s|%s|%s\n' '远程' '地址' '本地落后' '本地领先'; \
		printf '%s|%s|%s|%s\n' '----------' '----------' '--------' '--------'; \
		git remote | while IFS= read -r r; do \
			ref="refs/remotes/$$r/main"; \
			url=$$(git remote get-url "$$r" 2>/dev/null || echo '-'); \
			desc=$$(git config --get "remote.$$r.description" 2>/dev/null || true); \
			if [ -z "$$desc" ]; then \
				owner=$$(printf '%s\n' "$$url" \
					| sed -E 's#^(https?|ssh)://[^/]+/##; s#^git@[^:]+:##; s#/.*$$##; s#\.git$$##'); \
				case "$$r" in \
					upstream) role='fork 来源' ;; \
					origin) role='你 fork 出来的仓库' ;; \
					*) role='' ;; \
				esac; \
				if [ -n "$$owner" ] && [ -n "$$role" ]; then \
					desc="$${owner}（$${role}）"; \
				else \
					desc="$$url"; \
				fi; \
			fi; \
			if git show-ref --verify --quiet "$$ref"; then \
				behind=$$(git rev-list --count HEAD.."$$r/main"); \
				ahead=$$(git rev-list --count "$$r/main"..HEAD); \
			else \
				behind='-'; ahead='-'; \
			fi; \
			printf '%s|%s|%s|%s\n' "$$r" "$$desc" "$$behind" "$$ahead"; \
		done; \
	} | column -t -s '|'

.PHONY: sync
sync: ## 按 GIT_REMOTE 顺序先全部拉取合并，再统一推送（保留本地未提交改动）
	@IFS=,; for r in $$GIT_REMOTE; do \
		git fetch "$$r" && git merge --ff-only "$$r/main" || exit 1; \
	done
	@IFS=,; for r in $$GIT_REMOTE; do git push "$$r" HEAD || exit 1; done
	@echo "同步完成！"

.PHONY: upstream
upstream: ## 跟上上游(PraxiGEN)：拉取上游最新并合并 upstream/main 到当前分支
	git fetch upstream
	git merge upstream/main --no-edit
	@echo "已合并 upstream/main 到当前分支"

.PHONY: push
push: ## 推送到所有远程仓库
	@IFS=,; for r in $$GIT_REMOTE; do git push "$$r" HEAD || exit 1; done
	@echo "推送完成！"

.PHONY: push-force
push-force: ## 强制推送到所有远程仓库（忽略冲突）
	@IFS=,; for r in $$GIT_REMOTE; do git push --force "$$r" HEAD || exit 1; done
	@echo "强制推送完成！"

#####################
## 同步 相关
#####################

# 同步 CI 模板脚本（缺失下载，sha256 不同则更新）
.PHONY: fetch-scripts
fetch-scripts:
	@echo "[Scripts] 同步 CI 模板脚本..."
	sh scripts/ci/fetch-scripts.sh

# 更新 fetch-scripts.sh 自身（按 CI 平台自动选源）
.PHONY: update-fetch-scripts
update-fetch-scripts:
	mkdir -p scripts/ci
	@platform=default; \
	if [ "$${GITHUB_ACTIONS:-}" = "true" ]; then \
		platform=github; \
	elif [ "$${CNB:-}" = "true" ]; then \
		platform=cnb; \
	fi; \
	case "$$platform" in \
		github) url='https://raw.githubusercontent.com/dtapps/ci-templates/main/scripts/ci/fetch-scripts.sh' ;; \
		*) url='https://cnb.cool/dtapp/ci-templates/-/git/raw/main/scripts/ci/fetch-scripts.sh' ;; \
	esac; \
	echo "[Scripts] 更新 fetch-scripts.sh 自身 (platform=$$platform, url=$$url)"; \
	curl -fsSL "$$url" -o scripts/ci/fetch-scripts.sh