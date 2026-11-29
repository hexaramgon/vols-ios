import sys, xml.etree.ElementTree as ET
def rows(path):
    root=ET.parse(path).getroot()
    node=root.find('node'); schema=node.find('schema')
    cols=[c.find('mnemonic').text for c in schema.findall('col')]
    ids={}
    out=[]
    def val(el):
        if el is None: return None
        if 'ref' in el.attrib: return ids.get(el.attrib['ref'])
        v=(el.attrib.get('fmt'), el.text, el)
        if 'id' in el.attrib: ids[el.attrib['id']]=v
        # register nested ids
        for sub in el.iter():
            if sub is not el and 'id' in sub.attrib: ids[sub.attrib['id']]=(sub.attrib.get('fmt'), sub.text, sub)
        return v
    for r in node.findall('row'):
        vals=[val(c) for c in list(r)]
        d={}
        for c,v in zip(cols, vals): d[c]=v
        out.append(d)
    return out
kind=sys.argv[2]
rs=rows(sys.argv[1])
if kind=='hitches':
    for d in rs:
        proc=d.get("process"); proc=(proc[0] if proc else None) or "-"
        nar=d.get("narrative-description"); nar=(nar[0] if nar else None) or ""
        st=int(d['start'][1])/1e9; du=d['duration'][0]
        print(f"{st:8.3f}s  {du:>9}  {proc:<22} {nar}")
else:
    for d in rs:
        vals={k:(v[0] if v else None) for k,v in d.items()}
        print(vals)
