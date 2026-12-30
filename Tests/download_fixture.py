"""Local child process used to exercise the Swift downloader without a network."""
import sys
import time

print('{"bytes":10,"total":100}', flush=True)
if sys.argv[1] == 'cancel':
    time.sleep(10)
elif sys.argv[1] == 'error':
    print('{"error":"NetworkError"}')
    sys.exit(1)
else:
    print('{"done":true}')
