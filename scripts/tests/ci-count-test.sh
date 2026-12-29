#!/bin/bash
# Run the real test steps in an empty directory, with a fake test command.
set -euo pipefail
cd "$(dirname "$0")/../.."
root=$(mktemp -d)
trap 'rm -rf "$root"' EXIT
mkdir "$root/scripts"
cat > "$root/scripts/test.sh" <<'STUB'
#!/bin/sh
echo "$OUTPUT"
exit "$EXIT_CODE"
STUB
chmod +x "$root/scripts/test.sh"
ln -s scripts/test.sh "$root/swift"
export PATH="$root:$PATH" PART=all RUNNER_TEMP="$root"
for workflow in ci-mac ci-linux; do
  sed -n '/^      - name: Test\( portable targets\)\{0,1\}$/,/^      - name:/p' ".github/workflows/$workflow.yml" |
    sed -n '/^          /s/^          //p' > "$root/step"
  grep -q 'test.*--skip-build' "$root/step"
  for result in empty zero positive failed; do
    export OUTPUT='Test run with 12 tests in 2 suites passed' EXIT_CODE=0
    expected=1
    case $result in
      empty) OUTPUT='' ;;
      zero) OUTPUT='Test run with 0 tests in 0 suites passed' ;;
      positive) expected=0 ;;
      failed) EXIT_CODE=7; expected=7 ;;
    esac
    code=0
    (cd "$root" && bash -eo pipefail step) > /dev/null || code=$?
    echo "$workflow $result expected $expected got $code"
    [[ $code == "$expected" ]]
  done
done
