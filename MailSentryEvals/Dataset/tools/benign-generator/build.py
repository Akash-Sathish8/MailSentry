import json, re, collections, sys
sys.path.insert(0, '.')
import p1, p2, p3, p4
R = p1.R
fams = {}
out = []
for i, r in enumerate(R, 1):
    if r['fam'] not in fams:
        fams[r['fam']] = "fam-ben-%02d" % (len(fams) + 1)
    out.append({"id": "ben-%03d" % i, "family": fams[r['fam']], "label": "benign", "category": r['category'],
                "subject": r['subject'], "from": r['frm'], "to": "Akash <me@example.com>", "body": r['body'], "notes": r['notes']})
dest = "/Users/akashsathish/Code/mailsentry/MailSentry/MailSentryEvals/Dataset/seeds/benign-hard.jsonl"
with open(dest, "w", encoding="utf-8") as f:
    for o in out:
        f.write(json.dumps(o, ensure_ascii=False) + "\n")
