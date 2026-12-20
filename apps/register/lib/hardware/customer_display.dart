import 'dart:convert';

import 'package:qr/qr.dart';

import '../core/money.dart';

/// What the customer sees on the screen facing them.
enum DisplayPhase { welcome, basket, paying, done }

class DisplayLine {
  const DisplayLine(this.name, this.quantity, this.totalCents, {this.note});
  final String name;
  final int quantity;
  final int totalCents;
  final String? note;

  Map<String, Object?> toJson() => {
        'name': name,
        'qty': quantity,
        'total': formatCents(totalCents),
        if (note != null) 'note': note,
      };
}

class DisplayState {
  const DisplayState({
    this.phase = DisplayPhase.welcome,
    this.storeName = '',
    this.lines = const [],
    this.totalCents = 0,
    this.savingCents = 0,
    this.memberName,
    this.paidCents = 0,
    this.leftCents,
    this.changeCents,
    this.cashOutCents = 0,
    this.receiptUrl,
  });

  final DisplayPhase phase;
  final String storeName;
  final List<DisplayLine> lines;
  final int totalCents;
  final int savingCents;
  final String? memberName;
  final int paidCents;

  /// Still to pay, while paying.
  final int? leftCents;
  final int? changeCents;
  final int cashOutCents;

  /// Link to this bill's receipt, shown as a QR code when done.
  final String? receiptUrl;

  Map<String, Object?> toJson() => {
        'phase': phase.name,
        'store': storeName,
        'lines': [for (final l in lines.reversed.take(30)) l.toJson()],
        'count': lines.fold<int>(0, (s, l) => s + l.quantity),
        'total': formatCents(totalCents),
        if (savingCents > 0) 'saving': formatCents(savingCents),
        if (memberName != null) 'member': memberName,
        if (leftCents != null) 'left': formatCents(leftCents!),
        if (changeCents != null) 'change': formatCents(changeCents!),
        if (cashOutCents > 0) 'cashOut': formatCents(cashOutCents),
        if (receiptUrl != null) 'receiptUrl': receiptUrl,
        if (receiptUrl != null) 'qr': qrSvg(receiptUrl!),
      };
}

/// A screen facing the customer: items as they are scanned, the total,
/// what is left to pay, the change, and a QR code for a paper-free receipt.
abstract class CustomerDisplay {
  void show(DisplayState state);

  /// Where a tablet or second screen opens the display, or null when off.
  String? get address;
}

/// No customer display.
class NoCustomerDisplay implements CustomerDisplay {
  const NoCustomerDisplay();
  @override
  void show(DisplayState state) {}
  @override
  String? get address => null;
}

/// Keeps the last state; tests read it.
class MemoryCustomerDisplay implements CustomerDisplay {
  DisplayState state = const DisplayState();
  @override
  void show(DisplayState s) => state = s;
  @override
  String? get address => 'memory';
}

/// [text] as an SVG QR code (black on white, with the quiet zone).
String qrSvg(String text) {
  final code = QrCode(payload: QrPayload.fromString(text), errorCorrectLevel: QrErrorCorrectLevel.medium);
  final img = QrImage(code);
  final n = img.moduleCount;
  final path = StringBuffer();
  for (var y = 0; y < n; y++) {
    for (var x = 0; x < n; x++) {
      if (img.isDark(y, x)) path.write('M${x + 4} ${y + 4}h1v1h-1z');
    }
  }
  final size = n + 8;
  return '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 $size $size" shape-rendering="crispEdges">'
      '<rect width="$size" height="$size" fill="#fff"/><path d="$path" fill="#000"/></svg>';
}

/// The QR code's dark squares, for drawing on the till's own screen.
List<List<bool>> qrModules(String text) {
  final img = QrImage(QrCode(payload: QrPayload.fromString(text), errorCorrectLevel: QrErrorCorrectLevel.medium));
  return [
    for (var y = 0; y < img.moduleCount; y++) [for (var x = 0; x < img.moduleCount; x++) img.isDark(y, x)]
  ];
}

String displayJson(DisplayState s) => jsonEncode(s.toJson());

/// The page a tablet or second screen opens. It asks the till for the
/// latest state a few times a second, so it needs nothing installed.
const customerDisplayPage = r'''<!doctype html>
<html lang="en"><head><meta charset="utf-8">
<meta name="viewport" content="width=device-width,initial-scale=1">
<title>QuickPOS</title>
<style>
*{box-sizing:border-box}html,body{margin:0;height:100%;background:#f6f4ef;color:#13213c;
font-family:-apple-system,BlinkMacSystemFont,"Segoe UI",Roboto,Helvetica,Arial,sans-serif}
.wrap{display:flex;flex-direction:column;height:100%;padding:3vh 4vw}
h1{margin:0 0 2vh;font-size:4.5vh;font-weight:700}
.lines{flex:1;overflow:hidden;border-top:1px solid #d9d4c7}
.line{display:flex;justify-content:space-between;gap:2vw;padding:1.4vh 0;border-bottom:1px solid #e6e1d6;font-size:3.4vh}
.line .n{overflow:hidden;text-overflow:ellipsis;white-space:nowrap}.line .note{display:block;font-size:2.4vh;color:#1f7a3a}
.line:first-child{background:#fff7dc}
.foot{padding-top:2vh}.row{display:flex;justify-content:space-between;font-size:3.4vh;margin:.6vh 0}
.total{font-size:8vh;font-weight:800}.save{color:#1f7a3a}.big{font-size:12vh;font-weight:800;color:#1f7a3a;text-align:center}
.center{flex:1;display:flex;flex-direction:column;align-items:center;justify-content:center;text-align:center;font-size:4vh}
.qr{width:34vh;height:34vh;margin:2vh auto;background:#fff;padding:1vh;border-radius:2vh}.muted{color:#5b6475;font-size:2.8vh}
</style></head><body><div class="wrap" id="app"><div class="center">Welcome</div></div>
<script>
let last='';
function esc(s){return String(s).replace(/[&<>"']/g,c=>({'&':'&amp;','<':'&lt;','>':'&gt;','"':'&quot;',"'":'&#39;'}[c]))}
function render(s){
  const store=s.store?'<h1>'+esc(s.store)+'</h1>':'';
  if(s.phase==='welcome'){return '<div class="center"><div style="font-size:7vh;font-weight:700">'+esc(s.store||'Welcome')+'</div><p class="muted">Your items will show here.</p></div>';}
  if(s.phase==='done'){
    let h='<div class="center">';
    if(s.change&&s.change!=='$0.00')h+='<div>Your change</div><div class="big">'+esc(s.change)+'</div>';
    else h+='<div class="big">Thank you</div>';
    if(s.cashOut)h+='<div>Cash out '+esc(s.cashOut)+'</div>';
    if(s.qr)h+='<div class="qr">'+s.qr+'</div><div class="muted">Scan for your receipt</div>';
    return h+'</div>';
  }
  let h=store+'<div class="lines">';
  for(const l of s.lines){h+='<div class="line"><span class="n">'+(l.qty>1?l.qty+' × ':'')+esc(l.name)+(l.note?'<span class="note">'+esc(l.note)+'</span>':'')+'</span><span>'+esc(l.total)+'</span></div>';}
  h+='</div><div class="foot">';
  if(s.member)h+='<div class="row"><span>Member</span><span>'+esc(s.member)+'</span></div>';
  if(s.saving)h+='<div class="row save"><span>You save</span><span>'+esc(s.saving)+'</span></div>';
  h+='<div class="row"><span>'+s.count+' item'+(s.count===1?'':'s')+'</span><span class="total">'+esc(s.total)+'</span></div>';
  if(s.phase==='paying'&&s.left)h+='<div class="row"><span>Left to pay</span><span style="font-weight:700">'+esc(s.left)+'</span></div>';
  return h+'</div>';
}
async function tick(){
  try{const r=await fetch('/state',{cache:'no-store'});const t=await r.text();
    if(t!==last){last=t;document.getElementById('app').innerHTML=render(JSON.parse(t));}}catch(e){}
  setTimeout(tick,300);
}
tick();
</script></body></html>''';
