path = 'scripts/ci/check-apk-share.sh'
with open(path, 'r') as f:
    lines = f.readlines()

for i in range(186, 191):
    print(f"{i+1}: {repr(lines[i])}")
