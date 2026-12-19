#!/bin/bash
# ওয়ান-ক্লিক এডিটর ওয়েব অ্যাপ চালু করুন: ./start.sh  (PORT=8765)
cd "$(dirname "$0")"
exec python3 server.py
