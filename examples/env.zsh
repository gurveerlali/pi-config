# Your shell env, sourced from ~/.zshrc. Project IDs, model names, flags, PATH and aliases only. NO secrets.
# Example: Claude Code on Vertex
# export CLAUDE_CODE_USE_VERTEX='1'
# export ANTHROPIC_VERTEX_PROJECT_ID='your-gcp-project'
# export CLOUD_ML_REGION='global'
export PATH="$HOME/.local/bin:$PATH"

# Hub: pi on Sonnet at low thinking, in your main checkout (see prompts/hub.md "Start")
# hub() { cd ~/your-repo && pi --model <provider>/claude-sonnet-<version> --thinking low "/hub $*"; }
# chub() { cd ~/your-repo && claude --model claude-sonnet-5-5 "/hub $*"; }
