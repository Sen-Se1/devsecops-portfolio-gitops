#!/bin/bash
# ─────────────────────────────────────────────────────────────
# promote.sh — GitOps image promotion without image rebuild
#
# Usage:
#   ./scripts/promote.sh <service> <tag> <from-env> <to-env>
#
# Examples:
#   ./scripts/promote.sh api 6e7293d2 dev staging
#   ./scripts/promote.sh api 6e7293d2 staging production
#   ./scripts/promote.sh frontend 6e7293d2 dev staging
#
# The script:
#   1. Reads the current image in <to-env> overlay
#   2. Replaces it with the new tag in the kustomization patch
#   3. Commits with a standard promotion message
#   4. Pushes — ArgoCD picks up the change and deploys automatically
# ─────────────────────────────────────────────────────────────
set -euo pipefail

SERVICE="${1:-}"
TAG="${2:-}"
FROM_ENV="${3:-}"
TO_ENV="${4:-}"

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
REGISTRY="sen5e1"

usage() {
  echo "Usage: $0 <service> <tag> <from-env> <to-env>"
  echo "  service  : api | frontend"
  echo "  tag      : git SHA tag (e.g. 6e7293d2...)"
  echo "  from-env : dev | staging"
  echo "  to-env   : staging | production"
  exit 1
}

[[ -z "$SERVICE" || -z "$TAG" || -z "$FROM_ENV" || -z "$TO_ENV" ]] && usage

OVERLAY="$REPO_ROOT/overlays/$TO_ENV/kustomization.yaml"
[[ ! -f "$OVERLAY" ]] && { echo "ERROR: $OVERLAY not found"; exit 1; }

IMAGE="${REGISTRY}/devsecops-portfolio-${SERVICE}:${TAG}"

echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
echo "  GitOps Promotion"
echo "  Service  : $SERVICE"
echo "  Tag      : $TAG"
echo "  Route    : $FROM_ENV → $TO_ENV"
echo "  Image    : $IMAGE"
echo "  Overlay  : overlays/$TO_ENV/kustomization.yaml"
echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"

# ── Show current image in target overlay ─────────────────────
CURRENT=$(grep -A1 "name: $SERVICE$" "$OVERLAY" 2>/dev/null | grep "value:" | awk '{print $2}' || \
          kubectl kustomize "$REPO_ROOT/overlays/$TO_ENV" 2>/dev/null | grep "image:" | grep "$SERVICE" | awk '{print $2}' | head -1)
echo ""
echo "  Current image in $TO_ENV : $CURRENT"
echo "  New image               : $IMAGE"
echo ""

# ── Confirm ───────────────────────────────────────────────────
read -rp "  Promote? [y/N] " CONFIRM
[[ "$CONFIRM" != "y" && "$CONFIRM" != "Y" ]] && echo "Aborted." && exit 0

# ── Update the kustomization patch ───────────────────────────
# Replace the image value for the target service
python3 - "$OVERLAY" "$SERVICE" "$IMAGE" << 'PYEOF'
import sys, re

overlay_path = sys.argv[1]
service      = sys.argv[2]
new_image    = sys.argv[3]

with open(overlay_path) as f:
    content = f.read()

# Pattern: find the patch block targeting the service Deployment
# and replace its image value
pattern = (
    r"(- op: replace\s+path: /spec/template/spec/containers/0/image\s+"
    r"value: [^\n]+\s+target:\s+kind: Deployment\s+name: " + re.escape(service) + r")"
)
replacement_template = (
    "- op: replace\n"
    "        path: /spec/template/spec/containers/0/image\n"
    "        value: {image}\n"
    "    target:\n"
    "      kind: Deployment\n"
    "      name: {service}"
).format(image=new_image, service=service)

new_content, n = re.subn(pattern, replacement_template, content, flags=re.MULTILINE)

if n == 0:
    # Fallback: direct string replacement of old image value
    old_pattern = r"(value: sen5e1/devsecops-portfolio-" + re.escape(service) + r":[^\n]+)"
    new_content, n = re.subn(old_pattern, f"value: {new_image}", content)

if n == 0:
    print(f"ERROR: could not find image for service '{service}' in {overlay_path}", file=sys.stderr)
    sys.exit(1)

with open(overlay_path, 'w') as f:
    f.write(new_content)

print(f"  Updated {overlay_path}")
PYEOF

# ── Verify the build still works ─────────────────────────────
echo ""
echo "  Verifying kustomize build..."
kubectl kustomize "$REPO_ROOT/overlays/$TO_ENV" > /dev/null
echo "  ✓ Build valid"

# ── Commit and push ───────────────────────────────────────────
cd "$REPO_ROOT"
git add "overlays/$TO_ENV/kustomization.yaml"
git commit -m "promote($TO_ENV): $SERVICE $FROM_ENV → $TO_ENV tag=$TAG

Promoted image without rebuild:
  ${REGISTRY}/devsecops-portfolio-${SERVICE}:${TAG}

Route: $FROM_ENV → $TO_ENV
ArgoCD will automatically apply this change."

git push

echo ""
echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
echo "  ✓ Promoted — ArgoCD will sync $TO_ENV shortly"
echo "  Monitor: kubectl get application devsecops-portfolio-$TO_ENV -n argocd"
echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
