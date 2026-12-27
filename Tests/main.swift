// Tests for SparkSync/Core against a simulated Spark. Not part of the app target.
// Run from the project root:
//   swiftc -swift-version 5 SparkSync/Core/*.swift Tests/main.swift -o /tmp/sparktests && /tmp/sparktests Tests
import Foundation
@MainActor final class FakeSpark {
  var id:[UInt8]?; var pairing=false; var files:[[UInt8]]=[]; var session:SparkSession!; var corrupt=false; var latePen=false; var strayOK=false; var deletes=0; var dieOnDelete=false; var maxCount=Int.max; var deleteError=false; var busyAfterDelete=false; var deletedAt=Date.distantPast; var needsCount=false; var needsPaper=false; var stale=false
  func at(_ s:Double,_ f:@escaping @MainActor()->Void){ Task{ @MainActor in try? await Task.sleep(nanoseconds:UInt64(s*1e9)); f() } }
  func out(_ op:UInt8,_ d:[UInt8]){ let m=[op,UInt8(d.count)]+d; let k=m.count/2; session.receive(Array(m[..<k])); session.receive(Array(m[k...])) }
  func write(_ b:[UInt8]) { precondition(Int(b[1])==b.count-2); DispatchQueue.main.async { MainActor.assumeIsolated { self.handle(b[0],Array(b[2...])) } } }
  var pend:[UInt8]=[]
  func handle(_ op:UInt8,_ a:[UInt8]) {
    switch op {
    case 0xe6: if a==id && !pairing {out(0xb3,[0])} else {pend=a; out(0xb3,[1,1])}
    case 0xe3: if a==[1] { if pairing { at(0.02){ self.out(0xe4,[0]) } } } else {out(0xb3,[0])}
    case 0xe5: id=pend; pairing=false; out(0xb3,[0])
    case 0xb6: precondition(a.count==6); out(0xb3,[0])
    case 0xb9: out(0xba,[0x44,1])
    case 0xb1: precondition(a==[1]); if needsPaper {stale=false}; out(0xb3,[0])
    case 0xc1: if needsCount {stale=false}; let k=min(files.count,maxCount); out(0xc2,[UInt8(k>>8),UInt8(k&255)])
    case 0xc5: if stale {out(0xb3,[1]); return}; if busyAfterDelete && Date().timeIntervalSince(deletedAt)<0.2 {out(0xb3,[1]); return}; if files.count%2==0 {out(0xc7,[0,0,0,9])}; out(0xcd,[0x26,0x12,0x26,0x18,0x42,UInt8(files.count%10)])
    case 0xc3: out(0xc8,[0xbe]); let f=files[0]; let chunks=stride(from:0,to:f.count,by:20).map{Array(f[$0..<min($0+20,f.count)])}
      let c=CRC32.checksum(f) ^ (corrupt ? 1:0)
      for (i,k) in chunks.enumerated() where !(latePen && i==chunks.count-1) {session.receivePen(k)}
      out(0xc8,[0xed]); out(0xc9,[UInt8(c>>24),UInt8(c>>16&255),UInt8(c>>8&255),UInt8(c&255)])
      if latePen {let l=chunks.last!; at(0.15){self.session.receivePen(l)}}
    case 0xca: if dieOnDelete {session.fail(.disconnected);return}; files.removeFirst(); deletes+=1; deletedAt=Date(); if needsCount || needsPaper {stale=true}; if deleteError {out(0xb3,[1])}; if strayOK {out(0xb3,[0])}
    default: fatalError("op \(op)") } }
  func connect()->SparkSession{ session=SparkSession(timeout:0.3){[unowned self] b in self.write(b)}; return session }
}
func ck(_ c:Bool,_ n:String){ print(c ? "ok  ":"FAIL",n); if !c {exit(1)} }
let dir=CommandLine.arguments[1]
// differential decode
let cases=try JSONSerialization.jsonObject(with:Data(contentsOf:URL(fileURLWithPath:dir+"/cases.json"))) as! [[String:Any]]
var bad=0
for c in cases { let raw=(c["raw"] as! [NSNumber]).map{$0.uint8Value}; let want=(c["strokes"] as! [[[NSNumber]]]).map{$0.map{$0.map{$0.intValue}}}
  let g=try StrokeFile(raw); if !g.isComplete || g.strokes.map({$0.map{[$0.x,$0.y,$0.pressure]}}) != want {bad+=1} }
ck(bad==0,"\(cases.count) files decode identically to Tuhi")
var rng=SystemRandomNumberGenerator()
for c in cases.prefix(150) { let raw=(c["raw"] as! [NSNumber]).map{$0.uint8Value}
  for _ in 0..<100 { var r=raw; for _ in 0..<5 { r[Int.random(in:4..<r.count,using:&rng)]=UInt8.random(in:0...255,using:&rng)}; _ = try? StrokeFile(Array(r.prefix(Int.random(in:0...r.count)))) } }
ck(true,"15000 corrupted or truncated files don't crash")
ck(CRC32.checksum(Array("123456789".utf8))==0xcbf43926,"crc32")
let now=Date(timeIntervalSince1970:1798329120); ck(SparkSession.decodeTime(SparkSession.encodeTime(now))==now,"time round trip"); ck(SparkSession.decodeTime([0,0,0,0,0,0])==nil,"unset clock rejected")
let P=InkPoint(x:1000,y:2000,pressure:0)
for t in 0..<4 {let l=PageLayout(quarterTurns:t);let q=l.position(P);ck(q.x>=0&&q.y>=0&&q.x<=l.size.width&&q.y<=l.size.height,"rotation \(t) in bounds (\(q.x),\(q.y))")}
let files=cases.prefix(3).map{($0["raw"] as! [NSNumber]).map{$0.uint8Value}}
let store=try PageStore(folder:FileManager.default.temporaryDirectory.appendingPathComponent("sparksync-test-"+UUID().uuidString))
let s=FakeSpark(); s.pairing=true; var pressed=false; let id:[UInt8]=[1,2,3,4,5,6]
try await s.connect().pair(id:id){pressed=true}; ck(pressed && s.id==id,"pairing")
s.files=Array(files); s.latePen=true; s.strayOK=true
var bat:SparkSession.Battery?
var n=try await s.connect().sync(id:id,onBattery:{bat=$0}){ _ = try store.save($0) }
ck(n==3&&s.deletes==3&&store.all().count==3&&bat?.percent==68,"3 pages saved, then deleted; late pen data and stray OK handled")
ck(store.all().allSatisfy{!store.strokes(of:$0).isEmpty},"stored pages decode")
n=try await s.connect().sync(id:id){_ in}; ck(n==0,"nothing to sync")
do{ _=try await s.connect().sync(id:[9,9,9,9,9,9]){_ in}; ck(false,"x")}catch{ck(error as? SparkError == .notPaired,"wrong ID reported as not paired")}
s.files=[files[0]]; s.latePen=false; s.corrupt=true; s.deletes=0
do{ _=try await s.connect().sync(id:id){_ in}; ck(false,"x")}catch{ck(error as? SparkError == .badChecksum&&s.deletes==0,"damaged page is not deleted")}
s.corrupt=false
struct Full:Error{}
do{ _=try await s.connect().sync(id:id){_ in throw Full()}; ck(false,"x")}catch{ try await Task.sleep(nanoseconds:50_000_000); ck(error is Full&&s.deletes==0&&s.files.count==1,"page is not deleted when saving fails")}
s.files=Array(files); s.maxCount=1; s.deletes=0
n=try await s.connect().sync(id:id){_ in}; ck(n==3&&s.deletes==3,"all pages synced when the count reports one at a time")
s.maxCount=Int.max
s.files=Array(files); s.strayOK=false; s.busyAfterDelete=true; s.deletedAt=Date.distantPast
n=try await s.connect().sync(id:id){_ in}; ck(n==3,"waits after a delete before asking for the next page")
s.busyAfterDelete=false; s.files=Array(files); s.deleteError=true
n=try await s.connect().sync(id:id){_ in}; ck(n==3,"a status sent for the delete is swallowed")
s.deleteError=false
s.files=Array(files); s.needsCount=true
n=try await s.connect().sync(id:id){_ in}; ck(n==3,"counts again after a delete")
s.needsCount=false; s.stale=false; s.files=Array(files); s.needsPaper=true
n=try await s.connect().sync(id:id){_ in}; ck(n==3,"recovers from error 1 by setting paper mode again")
s.needsPaper=false; s.stale=false; s.files=[files[0]]
let before=store.all().count; s.dieOnDelete=true
_ = try? await s.connect().sync(id:id){ _ = try store.save($0) }; s.dieOnDelete=false
_ = try await s.connect().sync(id:id){ _ = try store.save($0) }
ck(store.all().count==before+1,"disconnect before delete gives no duplicate")
s.pairing=false
do{try await s.connect().pair(id:id,buttonTimeout:0.2){};ck(false,"x")}catch{ck(error as? SparkError == .timeout("waiting for the button press"),"no button press times out")}
let old=try JSONDecoder().decode(Page.self,from:Data(#"{"id":"a","date":0,"quarterTurns":1}"#.utf8)); ck(old.savedToPhotos==nil&&old.quarterTurns==1,"pages stored by the first version still load")
print("ALL PASS")
