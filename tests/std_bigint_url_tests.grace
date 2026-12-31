// Signed arithmetic, base conversions, URL parsing and RFC 3986 reference resolution.

use std.str
use std.bigint
use std.bigint.{BigInt}
use std.url
use std.url.{Url, QueryParams}

// ===========================================================================
// 1. `std.bigint` Tests
// ===========================================================================

test "std.bigint: constructors, parsing, queries, i64 boundaries & byte codecs" {
    let z = BigInt.zero()
    let o = BigInt.one()
    assert o.add(o).to_i64() == 2
    assert o.to_i64() == 1
    assert z.is_zero()
    assert !z.is_neg()
    assert !z.is_pos()
    assert z.is_even()
    assert !z.is_odd()
    assert z.bit_len() == 0
    assert z.to_i64() == 0
    assert str.eq(z.to_str(), "0")
    assert str.eq(z.to_hex(), "0")

    assert !o.is_zero()
    assert o.is_pos()
    assert !o.is_neg()
    assert !o.is_even()
    assert o.is_odd()
    assert o.bit_len() == 1
    assert o.to_i64() == 1
    assert str.eq(o.to_str(), "1")
    assert str.eq(o.to_hex(), "1")

    // Full i64 range including i64::MAX and i64::MIN
    let imax: i64 = 9223372036854775807
    let imin: i64 = -9223372036854775807 - 1
    var bmax = BigInt.from_i64(imax)
    var bmin = BigInt.from_i64(imin)
    assert bmax.to_i64() == imax
    assert bmin.to_i64() == imin
    assert str.eq(bmax.to_str(), "9223372036854775807")
    assert str.eq(bmin.to_str(), "-9223372036854775808")
    assert str.eq(bmax.to_hex(), "7fffffffffffffff")
    assert str.eq(bmin.to_hex(), "-8000000000000000")
    assert bmax.bit_len() == 63
    assert bmin.bit_len() == 64
    assert bmin.add(o).to_i64() == -9223372036854775807
    assert bmax.add(o).to_i64() == imax // saturates cleanly
    assert bmin.sub(o).to_i64() == imin // saturates cleanly

    // Canonical zero from "-0", "+0", "0x0", "0b0"
    let nz = BigInt.from_str("-0")
    assert nz.is_zero()
    assert !nz.neg
    assert BigInt.from_str("  +000_000  ").is_zero()
    assert BigInt.from_str("-0x0000").is_zero()
    assert BigInt.from_str("0b0000_0000").is_zero()

    // Decimal, hex, binary, octal with underscores and signs
    let dec = BigInt.from_str("  +123_456_789_012_345_678_901_234_567_890 ")
    assert str.eq(dec.to_str(), "123456789012345678901234567890")
    let hex_v = BigInt.from_str("0xDEAD_BEEF_CAFE_BABE_0123_4567_89AB_CDEF")
    assert str.eq(hex_v.to_hex(), "deadbeefcafebabe0123456789abcdef")
    let hex_neg = BigInt.from_str("-0X1_0000_0000_0000_0000")
    assert hex_neg.is_neg()
    assert str.eq(hex_neg.to_hex(), "-10000000000000000")
    assert hex_neg.bit_len() == 65

    let bin_v = BigInt.from_str("0b1111_0000_1010_0101_1100_0011_0110_1001_1")
    assert str.eq(bin_v.to_hex(), "1e14b86d3")
    assert bin_v.bit_len() == 33

    let oct_v = BigInt.from_str("-0o777_777_777_777")
    assert str.eq(oct_v.to_hex(), "-fffffffff")

    // abs & negate
    assert hex_neg.abs().eq(BigInt.from_str("0x10000000000000000"))
    assert hex_neg.negate().eq(hex_neg.abs())
    assert z.negate().is_zero()
    assert !z.negate().neg

    // Big-endian bytes round-trip (zero, leading zeros, multi-limb)
    let zb = z.to_be_bytes()
    assert zb.len() == 1 && zb[0] == 0
    assert BigInt.from_be_bytes(zb).is_zero()
    assert BigInt.from_be_bytes(Bytes.new()).is_zero()

    var padded = Bytes.with_capacity(8)
    padded.push(0); padded.push(0); padded.push(0x01); padded.push(0x00)
    padded.push(0xfe); padded.push(0xdc); padded.push(0xba); padded.push(0x98)
    let from_b = BigInt.from_be_bytes(padded)
    assert str.eq(from_b.to_hex(), "100fedcba98")
    let rt_b = from_b.to_be_bytes()
    assert rt_b.len() == 6
    assert rt_b[0] == 0x01 && rt_b[1] == 0x00 && rt_b[2] == 0xfe
    assert rt_b[3] == 0xdc && rt_b[4] == 0xba && rt_b[5] == 0x98

    let big_bytes = hex_v.to_be_bytes()
    assert big_bytes.len() == 16
    assert BigInt.from_be_bytes(big_bytes).eq(hex_v)
}

test "std.bigint: malformed digits, separators and zero-padded decimal chunks" {
    assert BigInt.from_str("").is_zero()
    assert BigInt.from_str("+").is_zero()
    assert BigInt.from_str("-0x").is_zero()
    assert BigInt.from_str("1__2").is_zero()
    assert BigInt.from_str("_12").is_zero()
    assert BigInt.from_str("-12_").is_zero()
    assert BigInt.from_str("0x_FF").is_zero()
    assert BigInt.from_str("0xF__F").is_zero()
    assert BigInt.from_str("0B10_").is_zero()
    assert BigInt.from_str("0b102").is_zero()
    assert BigInt.from_str("-0o78").is_zero()
    assert BigInt.from_str("0x1g").is_zero()
    assert BigInt.from_str("12.3").is_zero()
    let padded = bigint.from_str(" -1_000000000_000000001_000000010 ")
    assert str.eq(padded.to_str(), "-1000000000000000001000000010")
    assert bigint.from_be_bytes(padded.to_be_bytes()).eq(padded.abs())
    assert padded.to_i64() == -9223372036854775807 - 1
    assert padded.negate().to_i64() == 9223372036854775807
}

test "std.bigint: small signed arithmetic agrees with native integers" {
    var x: i64 = -12
    while x <= 12 {
        let a = bigint.from_i64(x)
        var y: i64 = -12
        while y <= 12 {
            let b = bigint.from_i64(y)
            let sum = bigint.add(a, b)
            let diff = bigint.sub(a, b)
            assert sum.to_i64() == x + y && sum.neg == (x + y < 0)
            assert diff.to_i64() == x - y && diff.neg == (x - y < 0)
            assert bigint.mul(a, b).to_i64() == x * y
            assert a.bit_and(b).to_i64() == (x & y)
            assert a.bit_or(b).to_i64() == (x | y)
            assert a.bit_xor(b).to_i64() == (x ^ y)
            if y != 0 {
                let qr = a.div_rem(b)
                assert qr.quot.to_i64() == x / y && qr.rem.to_i64() == x % y
                assert !qr.quot.is_zero() || !qr.quot.neg
                assert !qr.rem.is_zero() || !qr.rem.neg
            }
            y += 1
        }
        assert a.to_i64() == x
        x += 1
    }
}

test "std.bigint: comparisons, signed add/sub & limb carry/borrow cascades" {
    var a = BigInt.from_str("1073741823") // 2^30 - 1
    let b = BigInt.one()
    let c = a.add(b) // 2^30 = [0, 1]
    assert str.eq(c.to_str(), "1073741824")
    assert c.limbs.len() == 2 && c.limbs[0] == 0 && c.limbs[1] == 1
    assert c.sub(b).eq(a)
    assert a.sub(a).is_zero()
    assert !a.sub(a).neg

    // Multi-limb carry cascade: (2^120 - 1) + 1 = 2^120, and reverse borrow cascade
    let p120 = BigInt.one().shl(120)
    var p120_m1 = p120.sub(b)
    assert p120_m1.limbs.len() == 4
    assert p120_m1.add(b).eq(p120)
    assert p120.sub(p120_m1).eq(b)

    // Signed combinations & comparisons
    var neg_big = BigInt.from_str("-999999999999999999999999999999")
    var pos_big = BigInt.from_str("1000000000000000000000000000000")
    assert neg_big.lt(pos_big)
    assert neg_big.le(pos_big)
    assert pos_big.gt(neg_big)
    assert pos_big.ge(neg_big)
    assert neg_big.cmp(pos_big) == -1
    assert pos_big.cmp(neg_big) == 1
    assert pos_big.cmp(pos_big) == 0
    assert neg_big.add(pos_big).eq(b)
    assert pos_big.add(neg_big).eq(b)
    assert neg_big.sub(pos_big).eq(BigInt.from_str("-1999999999999999999999999999999"))
    assert pos_big.sub(neg_big).eq(BigInt.from_str("1999999999999999999999999999999"))
    assert neg_big.sub(neg_big).is_zero()
}

test "std.bigint: 100!, 2^256 - 1 & binary exponentiation (Python verified)" {
    // Compute 100! iteratively
    var fact = BigInt.one()
    var i: i64 = 2
    while i <= 100 {
        fact = fact.mul(BigInt.from_i64(i))
        i += 1
    }
    let want_f100 = "93326215443944152681699238856266700490715968264381621468592963895217599993229915608941463976156518286253697920827223758251185210916864000000000000000000000000"
    let want_f100_hex = "1b30964ec395dc24069528d54bbda40d16e966ef9a70eb21b5b2943a321cdf10391745570cca9420c6ecb3b72ed2ee8b02ea2735c61a000000000000000000000000"
    assert str.eq(fact.to_str(), want_f100)
    assert str.eq(fact.to_hex(), want_f100_hex)
    assert fact.bit_len() == 525

    // Divide 100! back down to 1 using the single-limb fast path.
    var cur = fact.clone()
    i = 100
    while i >= 2 {
        let dr = cur.div_rem(BigInt.from_i64(i))
        assert dr.rem.is_zero()
        cur = dr.quot
        i -= 1
    }
    assert cur.eq(BigInt.one())

    // 2^256 - 1 via pow AND shl
    let m256_pow = BigInt.from_i64(2).pow(256).sub(BigInt.one())
    let m256_shl = BigInt.one().shl(256).sub(BigInt.one())
    let want_m256 = "115792089237316195423570985008687907853269984665640564039457584007913129639935"
    let want_m256_hex = "ffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffff"
    assert m256_pow.eq(m256_shl)
    assert str.eq(m256_pow.to_str(), want_m256)
    assert str.eq(m256_pow.to_hex(), want_m256_hex)
    assert m256_pow.bit_len() == 256
    let mb = m256_pow.to_be_bytes()
    assert mb.len() == 32
    var bi: i64 = 0
    while bi < 32 {
        assert mb[bi] == 255
        bi += 1
    }

    // Edge cases of pow
    assert BigInt.zero().pow(0).eq(BigInt.one())
    assert BigInt.from_i64(-3).pow(5).eq(BigInt.from_i64(-243))
    assert BigInt.from_i64(-3).pow(6).eq(BigInt.from_i64(729))
    assert BigInt.from_i64(7).pow(-2).is_zero()
}

test "std.bigint: Karatsuba 1000-digit * 1000-digit & unbalanced 1500 * 500 (Python verified)" {
    let a1000_s = "6638887401272232655019142791600763443291825430670704166580001804851388462772845413494291356526314125401203221269039136645366740009687469103934786729479255937348861916235426161923395602417190722839053140243155002174215263243166815122220315239271032796511330780710894361063314849361371243989338549587902735122215608235316282462745635516524773820597775645433886090092851787743250812099193119114930403600631178161922776126604305202667090629271637449184704451179095507033500743850187847040932104699092761245227157016774603734758979816763028061593685615623602426187649866241841292372155452585492347729698405246812153247020557223522727514228899268198026667077210590329047941309702473774347831280234392691174028357941803559206358562117496660172857904300904089609184931346733681602178205299350725636899773699212952336111828559199464675015221471817500522699898889802330972620574333075339566879053828422640012545491527388952035508142938874437914771371090333819999513151580525657398059335887751607484335089029662"
    let b1000_s = "3630634072705401046335742436009150120220954907601309435782773889503875895979688514095088213954151387712356607669225086503051526400503747307169229715066140249669400057727423275163221043952811248934323491304639200133785412817675883411758846209747475554619673066173077869539998931382941575301671722644385194442933266303237029552619859414332856697988274860775625916380010148557499409333219720645754563748313932189361144912930521969279867282233984027167552775511417732737099842641651647082014096049997842018329764153204527577179152878070435308637128773448213858089625604415691415930750608602406343845833295482608316747173600972811412581914321416191710089174160149812632034857343195266399976958494739477501408261862313119872299602485415787015483220965880206032952976315924063248851072552713273528738715440262125170608210692537806003069675800753987425463338823218296074033844968820029764948348273824020090706931661501869949653196847677707445428169276742670249498349163934576213646208112303496183898480158960"
    let want_p1000 = "24103370803913582144186132505518383162255778256234575603669550764543024268357226416336689471762277203347353482129925577325129762610742290653242838946445760547955282626579430346450166214492208016165193415971514531163440224944193341313957770725951659278737973029183297692314088952610494707912164693338650258929296004445233656812985852987986531690780824923026245172609378048683067930387785625721673963455239432191516224880716291588761473661731828512173398343175696040060939055802259922421063791877415981562749786868636333630445947635744955087581023540774979075636348807227040742638945230529698942639335501102504689108722556295460155510206668101007028633769317231624193702119900104914482178837772134055159493557408031640027919733275191676597487301048058327192056030438759715349575613247925996515946637290201036183142606372678087663316660354897502969468350494890100543385102573008219414956296002810585616091316342421435420944910219870739463185571833884966188370023193801356569368992940041697265650682843755621852353859188102928629780587467223852469346715700312205062472009581408772881994356904171265950974108141087855692525808159871960918480313951270272669902473577244814923250044150996219914275437563070715104537611404944238639416708516330980335221810877074735151460871064456653788948413990614122447113690030758478359164186865533620998845445219775620310256764195918876843915818572711515746931708910771309009570228264167682496344712310566009968869543101618991307641680225044085343227684792531632075940801261873387982865959787304370247731855251629061411558964377518029636558423602092884586329778777724555395529489228920123464464860121319633557942219099493477391595582771925804679416724943596673762316751855517514660935907270740181323585527555310034377990944362494240808954634585936276923339055724304393186036150251825336745449341686940906495965128169954243351888403131880255931736174171072628050853378765724297993493936583608499329612926750811969176377179228682347496985514764821841132507281422465915071520"

    let a1000 = BigInt.from_str(a1000_s)
    let b1000 = BigInt.from_str(b1000_s)
    assert a1000.limbs.len() >= 100 // Definitely exercises Karatsuba recursion (>= 32 limbs)!
    assert b1000.limbs.len() >= 100
    assert str.eq(a1000.to_str(), a1000_s)
    assert str.eq(b1000.to_str(), b1000_s)

    var p1000 = a1000.mul(b1000)
    assert str.eq(p1000.to_str(), want_p1000)
    assert bigint.add(a1000, b1000).sub(b1000).eq(a1000)

    // Signed Karatsuba products
    let p_neg = a1000.negate().mul(b1000)
    assert p_neg.is_neg() && p_neg.abs().eq(p1000)
    assert a1000.negate().mul(b1000.negate()).eq(p1000)

    // Knuth Algorithm D inverse verification on 2000-digit product!
    let dr_exact = p1000.div_rem(a1000)
    assert dr_exact.quot.eq(b1000) && dr_exact.rem.is_zero()
    let extra = BigInt.from_i64(987654321)
    let dr_rem = p1000.add(extra).div_rem(b1000)
    assert dr_rem.quot.eq(a1000) && dr_rem.rem.eq(extra)

    // Unbalanced 1500-digit * 500-digit Karatsuba + 1500-digit / 500-digit Knuth D
    let a1500_s = "695995918645672243239402545147956249017451243737371008439522431201613685077327767025852901362725738391546339272097942263478374947592020523735732821074931032896667250689647908764917297105010710554825260445807825407364582065133891752734983309101987898633012060242652533172588362285209776829757776518173253726533027375841392733009083068347147919886077127595674790576604066441990264604271240570511868456023322322350522824272450330331995995558898538188212907306368760718817399828090154160125735447065731840938114527483967985293434802939496727609822378715337895605289818359932356739794076845056506078040773237002271572734167006145089774754637325665359707934076389250638341066948381213016703619920483534301328494159409226542008880312907922364387130312641655985508330653466862859081623380822174031441980491542428450696049718317490900453068429422857546088692136528920877027853643292523030315689342055147250262708750826050229595769346982379470523979375922428735589309389121830964745519200019882928109510940132135666741077313289375514675667446627139600540724862199270117542452216521971037282677215881601681340046113478546661690681274819355520079790659452527111514309676593237253120393799635518307826034724541027549116913866224231259104735072506824799528009939581563509028393184179047562377509423720684781041067824231180119463182979121879937974735251127497208041687362196112388035477826590353634714360858897615925826133564677147419811105255381829671206360980781903502505473061767524333146202740926147293663100735"
    let b500_s = "97413837615270663595961945159680075489553170454157973972845465667229660719513212945144021073746472694070870464238380421018548559141717772874582769504564146479532741735027218433437489181777268110563622508610122326752602400682549596563922125972863185355205531178126146815315900682181791777069882939793208177933212197264714692535109670497625078041228430753966488266838920926757156169373506245748279241922927507502856328449909345651715424792065121831913129901225945826300969560156331643810133595433037076"
    let want_p_unbal = "67799633399840647383551416188305899345217172307195265597229712483259676324123687225209104120506000042069340159280017679856619361467586971929060567581491105607222640192606069366724104890631196097366066698572393019211698990124716308829133209250273347350305393408637655246888038433839762602930838867818935413140073133422629408856040341409225817234984200896555300330702319539292787514725327023449073826124514269647681424976805180677554025746480952988564193427750139664226578439872890433177942757609682176472622099613525281221502779670787752748778362863124074955999014515685300545519698537204282970416565650998532973821540729460572424308353216174726275768657437002696844677773484467303649327637131990623950866449717586873769500477100614249884433870963419589927480051970643769892776633980992051686689613266379547880040690631319216830823216210428754622827109807518227248358701490121152168528851478148807208461536485647322438148210780371129806395326443196983027386235377908981284242610815613849191159703262990215448301027002863485222734979485014851512498953940520131715364661659930459052337896961462570618156265658699619560604700714285135622728225489533612725858023835252343964447561973365873473245951601612695286196156755822020574842897138311156512624704276415165466324036881557771073054895617223437375421999885828356650852269507963907500787225238856361565768485877903681711718019929719733045066756434700552681111373464221873129293256122466873926654111597281525026432772388155381761289490957588355133719414482041674168323765732129570929324824891423336214956297008772045305716619263850348623442503566231343477319020304620643076154097776398531167148200397487338452438588050097127711676903207067463990078246826367715369582474240375484354006571862421203997113935898674800465310651736432307771939670865155373401424241578398738877999761244457095418470958701368651512912281855516592259703468106569428769482650404604386100451210321034085580543511070608857474944563023144386131290616817478325710478285874796377850860"
    let want_q_unbal = "7144733599290696868735904730944806604009023737646935329754596160016298209368532085493181900107668307471364642051110848240913071768650499734764224020494715679868095361157782163949675944247585730277684853429456109303460252217002378367532061293779516765066301145046312132272796362206398483392372155672463599134375569585032880695430018143048629058004112979492681658092177941935554620349645350579571814737949135180143833369063890900766861547052162464910504549473846566086446573980760367984244812893180820354813689630818017272361937264105372086754327157689855140044470176208456453961981467046317301066907791804872250376838694508637693669446888538189124097439676174652039581181498325590142320842067759689453605495705792006863627876645530149909344157789992824275923355135324400829417886577938957228267946482564755312252196946646472910992243271158509493165787224737887904002358050785919968305511630272204431050853340884181364420837665051854939573175361262203122536696683799405292991519668044765872154126097610"
    let want_r_unbal = "35125952796217918995223501268032241676069890580665330912097381618056533262345235501083476469299375366787861915565898894255320824183124961751603714481298996450889147755030370310603355364930769591016453904722299131913171683346581834486791538474515607023930911470227778710381700425763480552742451350330085384314575707825513358050650578583451057714006892266416794881298164640097897485877951040633843101468775527174237745418283291588821270648613203386780643317721795273102523876467909588603352699338112375"

    let a1500 = BigInt.from_str(a1500_s)
    let b500 = BigInt.from_str(b500_s)
    assert str.eq(a1500.mul(b500).to_str(), want_p_unbal)
    assert str.eq(b500.mul(a1500).to_str(), want_p_unbal) // symmetric unbalanced branch
    let dr_u = a1500.div_rem(b500)
    assert str.eq(dr_u.quot.to_str(), want_q_unbal)
    assert str.eq(dr_u.rem.to_str(), want_r_unbal)
    assert dr_u.quot.mul(b500).add(dr_u.rem).eq(a1500)
}

test "std.bigint: Knuth Algorithm D (incl. D6 add-back trigger) & negative div/rem" {
    // Deterministic base-2^30 Knuth D6 add-back trigger (`qhat = B - 2`, `q_true = B - 3`)!
    let u_d6 = BigInt.from_str("664613999130397969972676284152545280")
    let v_d6 = BigInt.from_str("618970021948533146663256063")
    let dr_d6 = u_d6.div_rem(v_d6)
    assert str.eq(dr_d6.quot.to_str(), "1073741821")
    assert str.eq(dr_d6.rem.to_str(), "618970020795611645277634557")
    assert dr_d6.quot.mul(v_d6).add(dr_d6.rem).eq(u_d6)
    assert dr_d6.rem.lt(v_d6)

    // Sweep all 30 shift normalizations s = 0..29 in Knuth D
    let base_u = BigInt.from_str("0x123456789abcdef0123456789abcdef0123456789abcdef0")
    var sh: i64 = 0
    while sh < 30 {
        let dv = BigInt.from_str("0x1000000000000001").shl(sh).add(BigInt.from_i64(sh + 3))
        let dr = base_u.div_rem(dv)
        assert dr.quot.mul(dv).add(dr.rem).eq(base_u)
        assert !dr.rem.is_neg() && dr.rem.lt(dv)
        sh += 1
    }

    // All 4 sign combinations of truncated division & remainder
    let p7 = BigInt.from_i64(7)
    let n7 = BigInt.from_i64(-7)
    let p3 = BigInt.from_i64(3)
    let n3 = BigInt.from_i64(-3)

    assert p7.div(p3).to_i64() == 2 && p7.rem(p3).to_i64() == 1
    assert n7.div(p3).to_i64() == -2 && n7.rem(p3).to_i64() == -1
    assert p7.div(n3).to_i64() == -2 && p7.rem(n3).to_i64() == 1
    assert n7.div(n3).to_i64() == 2 && n7.rem(n3).to_i64() == -1

    // Multi-limb signed div/rem invariant: a == q * b + r
    let big_a = BigInt.from_str("9876543210987654321098765432109876543210")
    let big_b = BigInt.from_str("1234567890123456789012345")
    let neg_a = big_a.negate()
    let neg_b = big_b.negate()

    let dr1 = neg_a.div_rem(big_b)
    assert dr1.quot.is_neg() && dr1.rem.is_neg()
    assert dr1.quot.mul(big_b).add(dr1.rem).eq(neg_a)
    assert dr1.rem.abs().lt(big_b)

    let dr2 = big_a.div_rem(neg_b)
    assert dr2.quot.is_neg() && dr2.rem.is_pos()
    assert dr2.quot.mul(neg_b).add(dr2.rem).eq(big_a)

    let dr3 = neg_a.div_rem(neg_b)
    assert dr3.quot.is_pos() && dr3.rem.is_neg()
    assert dr3.quot.mul(neg_b).add(dr3.rem).eq(neg_a)

    // Dividend smaller than divisor, equal to divisor, exact negative multiple
    assert big_b.div(big_a).is_zero()
    assert big_b.rem(big_a).eq(big_b)
    assert big_a.div(big_a).eq(BigInt.one())
    assert big_a.rem(big_a).is_zero()
    let mult = neg_b.mul(BigInt.from_i64(42))
    let dr_m = mult.div_rem(big_b)
    assert dr_m.quot.to_i64() == -42 && dr_m.rem.is_zero() && !dr_m.rem.neg
}

test "std.bigint: modular powers, GCD and LCM" {
    let m2048 = BigInt.from_str("0xa45be8f6fa1ea3c55c79fbc0af70605a142c5256ce2687b5d53e14d19e6a2aa332d5b3a95dde805923b6a22f1abc581aa18982a4c4f8d71d99b618f6ba0d3f3f6981951d87520df943413a8e145ed067e5b781c4dd3dc291875168cc23f9c1beecf5de4720d25d5122ea50e0a8180a8d77006b334171e24f04ee8180c43669b1e4264f5b441ea3eaa6f3365b2bbef0e9a54f54c4debe13e92564aaf40dcdd76042a1ebafecf6ac65e0c7d39b0a64a00235bc394e3985e574b3253a2c9d13867b6f2860bcc389b08589ecf3ec01d32d21f40aaa14c3965b63397ab8a9f61691347d9c8b15943a4c580da8352ec46a28f051edb98d9afd97b792846bb979d56211")
    let a2048 = BigInt.from_str("0xc939f1556ce79812cd9cbbbcd04dbb556a73e279ca7ac98146e135d8f005f34d83ffe14ae7c8db7af51991f9913499985a508b02c37eaaccd197c39f55071a3efeaf8eeef29a67009b8c327ac0d182875d1a3fb9b84c244a395ff0ef5e262e09644e98c9703a8b5db4954e8254d48bdfc1efb2b8ab1aa352c75da7856ed68c9ca717e6f8e7035ee705fd72908c9ad90579fb235dfdfb8f4ab1c1a62b7319929c876c9a77fae987b8bd9350385a8ae0d5e655c1ef9802c465476632acefba188d5ee7b3cc6fb74b178767d7517d4b3b06f629f9fedb2f149254a007dcbe2532a6da3d7d6c0f89e72972abe808ee4e9907b4ddeaf43e51678ecc430f81a6c0c7b7")
    let e2048 = BigInt.from_str("0xe22e11750e9561feb9f3c9358ae3d0ecab81e97066019face607615037122a9e68ed46b27c81afc8b00273653ce5ff57d69e8c0c9dd194f040b94225d78d0fc4f08d457e14cef8819b45a21dbbd6a62b26b8d77484f2a5f23376d0b57ccda459a8c01502fd93f368b7594258cc20162ea1d95c4bde350e93198cd03300441883f2a1967a0a47c9499bc03db78f42ee03c8cd5c22dbccba22fca47e2dab6bbc6faf2cd05e24fdc3ad792837c6b9b29453e9e2cdf4b6ee87e1b48f90cce1d87b3ad93475defe2dadd65a3212edc91466830ab52afd38ae2824004fdf3f0acb6caaf7cc7b819b726ffee7ed2642bbb087216d8de0e6832494b41fbfab844988ce83")

    assert m2048.bit_len() == 2048
    assert a2048.bit_len() == 2048
    assert e2048.bit_len() == 2048

    // Compare single-limb and multi-limb exponents with reference values.
    let mp65537 = a2048.mod_pow(BigInt.from_i64(65537), m2048)
    assert str.eq(mp65537.to_hex(), "29cdf8735a6022829db0aab0e2a6a9cd166297b075294720f85565baed4f5a4b0c249a3aca30169254a804dbff061039216f282059fac49a4e4b37823ed0bcf446d9ff188eb44911a47ee3862434ad6731bc6c038884b798ba398b61639ae75ec545544acc7a46d00a5e7ad149f5f136159997ff87698ff174404ed5fd564811dc7286c610b59a593d3da26de1d1b8c4608ee16a76f7d7be359ea3151922afb2cd0e575e693f6940be05b4f2edf71c6c20e0a612b4bd66fd83e76f43eafd46f6b5453ae1eebafc9506e6b3c3e31e9a339b55eae03d2cfcdd86fde844b9e49fa426f78019b306dc01f6b8a64bb7d3de373147270477348eaf4447ca561cadf1e2")

    let mp_full = a2048.mod_pow(e2048, m2048)
    assert str.eq(mp_full.to_hex(), "4ceb88582faadcbb768c3974f2534d517256e0cfceeec97fe80a62faa2c14750f13a5aff70aa498dc327f3708263f09c3d864a0d5afaad02ada191ccb65b74f2bc9f3ec8a33ee515be8f79d97a17b9932ae487056850f6800d8109656bb7f423d7ec1eab8c320ab94c8083d176fedae06b3c00f69376773e29c9c0d315be237b0ddb75198976cdec9a3547d747cc77528cad332ce8ad45911026d6920378679f077c94110a0ac1d5d6db665f3c836b3762621bd15213ba8e5a3be6098d4a9c236784cffa6e91e12874252dd2a04f1c3912412eefc0f860902eb05b7b112411de9e63e06c2895831cec01032fcd556a8dca20cb650c485dc31f8ada41182622e9")

    // Negative base mod_pow (matches Python pow(-a, 65537, m))
    let mp_neg = a2048.negate().mod_pow(BigInt.from_i64(65537), m2048)
    assert str.eq(mp_neg.to_hex(), "7a8df0839fbe8142bec9510fccc9b68cfdc9baa658fd4094dce8af16b11ad05826b1196e93ae69c6cf0e9d531bb647e1801a5a846afe12834b6ae1747b3c824b22a79604f89dc4e79ec25707f02a2300b3fb15c154b90af8cd17dd6ac05eda6027b089fc54581681188bd60f5e2219576166d333ba08525d90ae32aac6e021a007b3c8953369099169b593ed49ed382544c0735a67c63c2aefc607def4ab27ad7593945183b7432522c21ea81c6d839614db933b84c87e772f3dcae8b2163f84b9e325dad4ceb3f0830640281eb492ee58b4bf3486695e85b27cd0653c31f19056a50afbe133705616ef8ee30c964ab920a6928923c909084e3ca1635d27702f")

    // mod_pow edge cases
    assert a2048.mod_pow(BigInt.zero(), m2048).eq(BigInt.one())
    assert a2048.mod_pow(BigInt.from_i64(5), BigInt.one()).is_zero()

    // Giant 124-digit GCD & LCM
    let gx = BigInt.from_str("9876543210987654321098765432109876543210987654321098765432101365432098806543209880654320988065432098806543209880654320987737")
    let gy = BigInt.from_str("1234567890123456789012345678901234567890123456789012345678907045679011934567901193456790119345679011934567901193456790119559")
    let want_g = BigInt.from_str("1000000000000000000000000000000000000000000000000000000000000037")
    assert gx.gcd(gy).eq(want_g)
    assert gx.negate().gcd(gy).eq(want_g)
    assert BigInt.zero().gcd(want_g).eq(want_g)
    assert BigInt.zero().gcd(BigInt.zero()).is_zero()
    assert BigInt.from_i64(12).lcm(BigInt.from_i64(18)).to_i64() == 36
    assert BigInt.from_i64(0).lcm(BigInt.from_i64(18)).is_zero()
}

test "std.bigint: bitwise ops (shl, shr, and, or, xor, bit_at) across limbs & negative signs" {
    // Unsigned multi-limb shifts across 30-bit limb boundaries
    let x = BigInt.from_str("0x123456789abcdef0123456789abcdef")
    assert x.shl(0).eq(x)
    assert x.shr(0).eq(x)
    assert x.shl(30).shr(30).eq(x)
    assert x.shl(29).shr(29).eq(x)
    assert x.shl(31).shr(31).eq(x)
    assert x.shl(127).shr(127).eq(x)
    assert x.shr(200).is_zero()

    // bit_at matches binary bits across limb boundaries
    let pattern = BigInt.from_str("0b10101010101010101010101010101010101010101") // 41 bits, alternating 1,0,...
    assert pattern.bit_len() == 41
    var bi: i64 = 0
    while bi < 41 {
        let want_b = if (bi & 1) == 0 { 1 } else { 0 }
        assert pattern.bit_at(bi) == want_b
        bi += 1
    }
    assert pattern.bit_at(41) == 0
    assert pattern.bit_at(-1) == 0

    // Positive bitwise ops
    let p1 = BigInt.from_str("0xff00ff00ff00ff00ff00ff00ff")
    let p2 = BigInt.from_str("0x0f0f0f0f0f0f0f0f0f0f0f0f0f")
    assert str.eq(p1.bit_and(p2).to_hex(), "f000f000f000f000f000f000f")
    assert str.eq(p1.bit_or(p2).to_hex(), "ff0fff0fff0fff0fff0fff0fff")
    assert str.eq(p1.bit_xor(p2).to_hex(), "f00ff00ff00ff00ff00ff00ff0")

    // Negative two's-complement bitwise & arithmetic shr (Python verified!)
    assert BigInt.from_i64(-5).shr(1).to_i64() == -3
    assert BigInt.from_i64(-4).shr(1).to_i64() == -2
    assert BigInt.from_i64(-1).shr(100).to_i64() == -1
    assert BigInt.from_i64(-1).bit_and(BigInt.from_i64(255)).to_i64() == 255
    assert BigInt.from_i64(-5).bit_and(BigInt.from_i64(-3)).to_i64() == -7
    assert BigInt.from_i64(-5).bit_xor(BigInt.from_i64(3)).to_i64() == -8

    let bw_a = BigInt.from_str("-39615456746064708108170634053")
    let bw_b = BigInt.from_str("1267669857073284951856536088011")
    let bw_c = BigInt.from_str("-52939179131922201278")
    assert str.eq(bw_a.bit_and(bw_b).to_str(), "1267668491107918790299090865291")
    assert str.eq(bw_a.bit_or(bw_b).to_str(), "-39614090780698546550725411333")
    assert str.eq(bw_a.bit_xor(bw_b).to_str(), "-1307282581888617336849816276624")
    assert str.eq(bw_a.bit_and(bw_c).to_str(), "-39615456793921105784794495998")
    assert str.eq(bw_a.bit_or(bw_c).to_str(), "-5082781455298339333")
    assert str.eq(bw_a.bit_xor(bw_c).to_str(), "39615456788838324329496156665")
    assert str.eq(bw_a.shr(37).to_str(), "-288240384150883679")
    assert str.eq(bw_a.shl(37).to_str(), "-5444706916494415936780124916647005782016")
}

// ===========================================================================
// 2. `std.url` Tests
// ===========================================================================

test "std.url: parsing, schemes, IPv6, userinfo, default ports & validation" {
    // Full HTTPS URL with uppercase scheme/host, explicit non-default port, query & fragment
    let u1 = Url.parse("  HTTPS://Alice:S3cr%40t@API.Example.COM:8443/v1/users%20list?role=admin&active=1#top  ")
    assert u1.is_valid()
    assert str.eq(u1.scheme, "https")
    assert str.eq(u1.username, "Alice")
    assert str.eq(u1.password, "S3cr@t")
    assert str.eq(u1.host, "api.example.com")
    assert str.eq(u1.hostname(), "api.example.com")
    assert u1.port == 8443
    assert u1.default_port() == 443
    assert u1.port_or_default() == 8443
    assert str.eq(u1.path, "/v1/users%20list")
    assert str.eq(u1.decoded_path(), "/v1/users list")
    assert str.eq(u1.query, "role=admin&active=1")
    assert str.eq(u1.fragment, "top")
    assert str.eq(u1.authority(), "Alice:S3cr%40t@api.example.com:8443")
    assert str.eq(u1.origin(), "https://api.example.com:8443")
    assert str.eq(u1.path_and_query(), "/v1/users%20list?role=admin&active=1")
    assert str.eq(u1.to_str(), "https://Alice:S3cr%40t@api.example.com:8443/v1/users%20list?role=admin&active=1#top")

    // Default ports across schemes
    let u_http = Url.parse("http://example.com")
    assert u_http.is_valid()
    assert u_http.port == -1 && u_http.port_or_default() == 80
    assert str.eq(u_http.path, "")
    assert str.eq(u_http.path_and_query(), "/")
    assert str.eq(u_http.origin(), "http://example.com")
    assert str.eq(u_http.to_str(), "http://example.com")

    let u_root = Url.parse("https://example.com:443/")
    assert u_root.is_valid()
    assert u_root.port == 443 && u_root.port_or_default() == 443
    assert str.eq(u_root.path, "/")
    assert str.eq(u_root.origin(), "https://example.com") // omits default port 443!
    assert str.eq(u_root.normalize().to_str(), "https://example.com/")

    let u_qonly = Url.parse("http://example.com?k=v")
    assert u_qonly.is_valid() && str.eq(u_qonly.path, "") && str.eq(u_qonly.path_and_query(), "/?k=v")

    assert Url.parse("ws://chat.local/room").port_or_default() == 80
    assert Url.parse("wss://chat.local/room").port_or_default() == 443
    assert Url.parse("postgres://pg:pw@db.local/app").port_or_default() == 5432
    assert url.default_port("redis") == 6379
    assert url.default_port("mysql") == 3306
    assert url.default_port("ftp") == 21
    assert url.default_port("file") == -1

    // IPv6 literals
    let u_v6 = Url.parse("http://[::1]:8080/health?ok=1")
    assert u_v6.is_valid()
    assert str.eq(u_v6.host, "[::1]")
    assert str.eq(u_v6.hostname(), "::1")
    assert u_v6.port == 8080
    assert str.eq(u_v6.authority(), "[::1]:8080")
    assert str.eq(u_v6.origin(), "http://[::1]:8080")
    assert str.eq(u_v6.to_str(), "http://[::1]:8080/health?ok=1")

    let u_v6_def = Url.parse("https://[2001:DB8::1]/v2")
    assert u_v6_def.is_valid()
    assert str.eq(u_v6_def.host, "[2001:db8::1]")
    assert str.eq(u_v6_def.hostname(), "2001:db8::1")
    assert u_v6_def.port == -1 && u_v6_def.port_or_default() == 443
    assert str.eq(u_v6_def.origin(), "https://[2001:db8::1]")

    // file:/// and opaque mailto:
    let u_file = Url.parse("file:///etc/hosts")
    assert u_file.is_valid()
    assert str.eq(u_file.scheme, "file")
    assert str.eq(u_file.host, "")
    assert str.eq(u_file.path, "/etc/hosts")
    assert str.eq(u_file.to_str(), "file:///etc/hosts")

    let u_file2 = Url.parse("file://localhost/var/log/app.log")
    assert u_file2.is_valid() && str.eq(u_file2.host, "localhost")
    assert str.eq(u_file2.to_str(), "file://localhost/var/log/app.log")

    let u_mail = Url.parse("mailto:hello@grace-lang.org?subject=Hi")
    assert u_mail.is_valid()
    assert str.eq(u_mail.scheme, "mailto")
    assert str.eq(u_mail.path, "hello@grace-lang.org")
    assert str.eq(u_mail.query, "subject=Hi")
    assert str.eq(u_mail.to_str(), "mailto:hello@grace-lang.org?subject=Hi")

    // Userinfo variations (user only, password only, unencoded @ in password)
    let u_u1 = Url.parse("ssh://deploy@prod.internal/repo")
    assert u_u1.is_valid() && str.eq(u_u1.username, "deploy") && str.eq(u_u1.password, "")
    assert str.eq(u_u1.to_str(), "ssh://deploy@prod.internal/repo")

    let u_u2 = Url.parse("redis://:secret@cache.local:6379/0")
    assert u_u2.is_valid() && str.eq(u_u2.username, "") && str.eq(u_u2.password, "secret")
    assert str.eq(u_u2.authority(), ":secret@cache.local:6379")

    // Strict rejection of malformed URLs
    assert !Url.parse("").is_valid()
    assert !Url.parse("relative/path").is_valid()
    assert !Url.parse("://no-scheme").is_valid()
    assert !Url.parse("1http://digit-start").is_valid()
    assert !Url.parse("ht!tp://bad-scheme").is_valid()
    assert !Url.parse("http:").is_valid()
    assert !Url.parse("https:/no-authority").is_valid()
    assert !Url.parse("http://example.com/a\nb").is_valid()
    assert !Url.parse("http://example.com/?x=1\r\ny=2").is_valid()
    assert !Url.parse("http:///empty-host").is_valid()
    assert !Url.parse("http://example.com:65536/").is_valid()
    assert !Url.parse("http://example.com:abc/").is_valid()
    assert !Url.parse("http://example.com:-1/").is_valid()
    assert !Url.parse("http://[::1/unclosed").is_valid()
    assert !Url.parse("http://[::1]junk/").is_valid()
    assert !Url.parse("http://[]/empty-v6").is_valid()
    assert !Url.parse("http://[nocolon]/").is_valid()
    assert !Url.parse("http://::1/unbracketed").is_valid()
    assert !Url.parse("http://bad host/path").is_valid()
}

test "std.url: RFC 3986 §5.4 complete relative resolution & §5.2.4 normalize_path vectors" {
    // Direct dot-segment normalization vectors
    assert str.eq(url.normalize_path("/a/b/c/./../../g"), "/a/g")
    assert str.eq(url.normalize_path("mid/content=5/../6"), "mid/6")
    assert str.eq(url.normalize_path("/a/b/."), "/a/b/")
    assert str.eq(url.normalize_path("/a/b/.."), "/a/")
    assert str.eq(url.normalize_path("/../../../g"), "/g")
    assert str.eq(url.normalize_path(""), "")

    // Official RFC 3986 §5.4 Normal & Abnormal resolution tests against Base = http://a/b/c/d;p?q
    let base = Url.parse("http://a/b/c/d;p?q")
    assert base.is_valid()

    // §5.4.1 Normal Examples
    assert str.eq(base.resolve("g:h").to_str(), "g:h")
    assert str.eq(base.resolve("g").to_str(), "http://a/b/c/g")
    assert str.eq(base.resolve("./g").to_str(), "http://a/b/c/g")
    assert str.eq(base.resolve("g/").to_str(), "http://a/b/c/g/")
    assert str.eq(base.resolve("/g").to_str(), "http://a/g")
    assert str.eq(base.resolve("//g").to_str(), "http://g")
    assert str.eq(base.resolve("?y").to_str(), "http://a/b/c/d;p?y")
    assert str.eq(base.resolve("g?y").to_str(), "http://a/b/c/g?y")
    assert str.eq(base.resolve("#s").to_str(), "http://a/b/c/d;p?q#s")
    assert str.eq(base.resolve("g#s").to_str(), "http://a/b/c/g#s")
    assert str.eq(base.resolve("g?y#s").to_str(), "http://a/b/c/g?y#s")
    assert str.eq(base.resolve(";x").to_str(), "http://a/b/c/;x")
    assert str.eq(base.resolve("g;x").to_str(), "http://a/b/c/g;x")
    assert str.eq(base.resolve("g;x?y#s").to_str(), "http://a/b/c/g;x?y#s")
    assert str.eq(base.resolve("").to_str(), "http://a/b/c/d;p?q")
    assert str.eq(base.resolve(".").to_str(), "http://a/b/c/")
    assert str.eq(base.resolve("./").to_str(), "http://a/b/c/")
    assert str.eq(base.resolve("..").to_str(), "http://a/b/")
    assert str.eq(base.resolve("../").to_str(), "http://a/b/")
    assert str.eq(base.resolve("../g").to_str(), "http://a/b/g")
    assert str.eq(base.resolve("../..").to_str(), "http://a/")
    assert str.eq(base.resolve("../../").to_str(), "http://a/")
    assert str.eq(base.resolve("../../g").to_str(), "http://a/g")

    // §5.4.2 Abnormal Examples
    assert str.eq(base.resolve("../../../g").to_str(), "http://a/g")
    assert str.eq(base.resolve("../../../../g").to_str(), "http://a/g")
    assert str.eq(base.resolve("/./g").to_str(), "http://a/g")
    assert str.eq(base.resolve("/../g").to_str(), "http://a/g")
    assert str.eq(base.resolve("g.").to_str(), "http://a/b/c/g.")
    assert str.eq(base.resolve(".g").to_str(), "http://a/b/c/.g")
    assert str.eq(base.resolve("g..").to_str(), "http://a/b/c/g..")
    assert str.eq(base.resolve("..g").to_str(), "http://a/b/c/..g")
    assert str.eq(base.resolve("./../g").to_str(), "http://a/b/g")
    assert str.eq(base.resolve("./g/.").to_str(), "http://a/b/c/g/")
    assert str.eq(base.resolve("g/./h").to_str(), "http://a/b/c/g/h")
    assert str.eq(base.resolve("g/../h").to_str(), "http://a/b/c/h")
    assert str.eq(base.resolve("g;x=1/./y").to_str(), "http://a/b/c/g;x=1/y")
    assert str.eq(base.resolve("g;x=1/../y").to_str(), "http://a/b/c/y")
    assert str.eq(base.resolve("g?y/./x").to_str(), "http://a/b/c/g?y/./x")
    assert str.eq(base.resolve("g?y/../x").to_str(), "http://a/b/c/g?y/../x")
    assert str.eq(base.resolve("g#s/./x").to_str(), "http://a/b/c/g#s/./x")
    assert str.eq(base.resolve("g#s/../x").to_str(), "http://a/b/c/g#s/../x")

    assert str.eq(base.resolve("http:g").to_str(), "http:g")

    // Empty-path base & protocol-relative & colon in path segment
    let empty_base = Url.parse("https://example.com")
    assert str.eq(empty_base.resolve("api/v1").to_str(), "https://example.com/api/v1")
    assert str.eq(empty_base.resolve("//cdn.example.com/assets/../app.js").to_str(), "https://cdn.example.com/app.js")
    assert str.eq(base.resolve("a/b:c").to_str(), "http://a/b/c/a/b:c")
    assert !base.resolve("a/b\tc").is_valid()
    assert str.eq(base.resolve("#part?in-fragment").to_str(), "http://a/b/c/d;p?q#part?in-fragment")
}

test "std.url: QueryParams (order-preserving, multi-value), fluent builder & percent/form codecs" {
    // Percent & form codecs (ASCII, reserved, UTF-8, invalid escapes)
    assert str.eq(url.percent_encode_component("hello world/a?b=c&d#e%20~_-."), "hello%20world%2Fa%3Fb%3Dc%26d%23e%2520~_-.")
    assert str.eq(url.percent_decode("hello%20world%2Fa%3Fb%3Dc%26d%23e%2520~_-."), "hello world/a?b=c&d#e%20~_-.")

    let uri_raw = "https://example.com/search?q=hello world&lang=café"
    let uri_enc = url.percent_encode(uri_raw)
    assert str.eq(uri_enc, "https://example.com/search?q=hello%20world&lang=caf%C3%A9")
    assert str.eq(url.percent_decode(uri_enc), uri_raw)

    // Invalid % sequences preserved cleanly
    assert str.eq(url.percent_decode("100% ok %ZZ %2"), "100% ok %ZZ %2")
    assert str.eq(url.percent_decode("%2f%2F"), "//")

    // Form encoding/decoding round-trip
    let form_orig = "a + b = c & 100% café!"
    let form_enc = url.form_encode(form_orig)
    assert str.eq(form_enc, "a+%2B+b+%3D+c+%26+100%25+caf%C3%A9%21")
    assert str.eq(url.form_decode(form_enc), form_orig)

    // QueryParams parsing (leading '?', multi-value, empty value, UTF-8, '+')
    var qp = QueryParams.parse("?tag=grace&q=hello+world&tag=systems&empty&tag=caf%C3%A9&&z=9")
    assert qp.len() == 6
    assert qp.has("tag") && qp.has("empty") && !qp.has("missing")
    assert str.eq(qp.get("tag"), "grace")
    assert str.eq(qp.get("q"), "hello world")
    assert str.eq(qp.get("empty"), "")
    assert str.eq(qp.get_or("missing", "fallback"), "fallback")
    assert str.eq(qp.get_or("empty", "fallback"), "")

    let tags = qp.get_all("tag")
    assert tags.len() == 3
    assert str.eq(tags.get(0), "grace")
    assert str.eq(tags.get(1), "systems")
    assert str.eq(tags.get(2), "café")

    // Order-preserving set (replaces first occurrence & drops duplicates), append & remove
    qp.set("tag", "fast")
    assert qp.len() == 4
    assert str.eq(qp.get("tag"), "fast")
    assert qp.get_all("tag").len() == 1
    assert str.eq(qp.key_at(0), "tag") && str.eq(qp.val_at(0), "fast")
    assert str.eq(qp.key_at(1), "q")

    qp.append("tag", "safe")
    assert qp.len() == 5
    let tags2 = qp.get_all("tag")
    assert tags2.len() == 2 && str.eq(tags2.get(0), "fast") && str.eq(tags2.get(1), "safe")

    qp.remove("empty")
    assert !qp.has("empty") && qp.len() == 4
    qp.remove("tag")
    assert !qp.has("tag") && qp.len() == 2
    assert str.eq(qp.to_str(), "q=hello+world&z=9")

    // Round-trip Url.query_params() + fluent Url builder
    var bq = QueryParams.new()
    bq.append("k", "a b")
    bq.append("k", "c+d")
    bq.set("page", "2")
    let built = Url.new("https", "api.grace.dev")
        .with_userinfo("bot", "p@ss")
        .with_port(8443)
        .with_path("/v1/items")
        .with_query_params(bq)
        .with_fragment("results")
    assert built.is_valid()
    let built_s = built.to_str()
    assert str.eq(built_s, "https://bot:p%40ss@api.grace.dev:8443/v1/items?k=a+b&k=c%2Bd&page=2#results")

    let reparsed = Url.parse(built_s)
    assert reparsed.is_valid()
    assert str.eq(reparsed.password, "p@ss")
    let rqp = reparsed.query_params()
    assert rqp.len() == 3
    let ks = rqp.get_all("k")
    assert ks.len() == 2 && str.eq(ks.get(0), "a b") && str.eq(ks.get(1), "c+d")
    assert str.eq(rqp.get("page"), "2")
}

test "std.url: empty and missing components have different resolution semantics" {
    let base = Url.parse("https://user:@example.com:443/a/../p?q#old")
    assert str.eq(base.authority(), "user:@example.com:443")
    assert str.eq(base.resolve("").to_str(), "https://user:@example.com:443/a/../p?q")
    assert str.eq(base.resolve("#").to_str(), "https://user:@example.com:443/a/../p?q#")
    assert str.eq(base.resolve("?").to_str(), "https://user:@example.com:443/a/../p?")
    let empty = base.resolve("?#").normalize()
    assert empty.has_query && empty.has_fragment
    assert str.eq(empty.to_str(), "https://user:@example.com/p?#")
    assert str.eq(empty.path_and_query(), "/p?")
    assert empty.query_params().is_empty()
    assert str.eq(empty.resolve("#next").to_str(), "https://user:@example.com/p?#next")
    assert str.eq(empty.resolve("child").to_str(), "https://user:@example.com/child")
    assert str.eq(empty.resolve("//other/a/../b?#").to_str(), "https://other/b?#")
    assert str.eq(empty.resolve("file:///a/../b?#").to_str(), "file:///b?#")
    assert str.eq(base.to_str(), "https://user:@example.com:443/a/../p?q#old")
    assert str.eq(url.parse("demo:///path").to_str(), "demo:///path")
    assert str.eq(url.parse("demo:/path").to_str(), "demo:/path")
    assert str.eq(url.normalize_path(".././child//a/../"), "child//")
    assert str.eq(url.normalize_path("/x//y/../../a/%2E%2E"), "/x/a/%2E%2E")
}

test "std.url: validate authorities and IPv6 groups for parsed and constructed URLs" {
    assert Url.parse("https://[::]").is_valid()
    assert Url.parse("http://[1:2:3:4:5:6:7:8]/").is_valid()
    assert Url.parse("http://[1:2:3:4:5:6:7::]/").is_valid()
    assert Url.parse("http://[::ffff:192.0.2.128]:65535/").is_valid()
    assert Url.parse("http://[fe80::1%25eth0]/").is_valid()
    assert Url.parse("http://example.com:0000080/").port == 80
    assert Url.parse("http://example.com:0/").port == 0
    assert !Url.parse("http://example.com:9999999999999999999999/").is_valid()
    assert !Url.parse("http://[1:2]/").is_valid()
    assert !Url.parse("http://[1:2:3:4:5:6:7:8:9]/").is_valid()
    assert !Url.parse("http://[1:2:3:4:5:6:7:8::]/").is_valid()
    assert !Url.parse("http://[1::2::3]/").is_valid()
    assert !Url.parse("http://[:::]/").is_valid()
    assert !Url.parse("http://[12345::1]/").is_valid()
    assert !Url.parse("http://[gg::1]/").is_valid()
    assert !Url.parse("http://[::ffff:192.0.2.300]/").is_valid()
    assert !Url.parse("http://[::ffff:192.0.2]/").is_valid()
    assert !Url.parse("http://[fe80::1%25]/").is_valid()
    assert !Url.parse("http://bad%host/").is_valid()
    assert !Url.parse("http://bad%2fhost/").is_valid()
    assert !Url.new("https", "").is_valid()
    assert !Url.new("https", "name:123").is_valid()
    assert !Url.new("https", "bad host").is_valid()
    assert !Url.new("https", "name/path").is_valid()
    assert !Url.new("https", "[::1]junk").is_valid()
    assert !Url.new("https", "ok").with_port(65536).is_valid()
    assert !Url.parse("mailto:user@example.org").with_port(80).is_valid()
    let ipv6 = Url.new("HTTPS", "2001:DB8::1").with_port(9443)
    assert str.eq(ipv6.host, "[2001:db8::1]")
    assert str.eq(ipv6.hostname(), "2001:db8::1")
    assert str.eq(ipv6.to_str(), "https://[2001:db8::1]:9443")
}

test "std.url: builder preserves component boundaries, escaping and query key order" {
    let base = Url.new("https", "example.com")
    let built = base.with_path("a b/%2F?c#d").with_query("?q=x#y&raw=100%").with_fragment("#a b")
    assert str.eq(built.to_str(), "https://example.com/a%20b/%2F%3Fc%23d?q=x%23y&raw=100%25#a%20b")
    assert str.eq(built.path_and_query(), "/a%20b/%2F%3Fc%23d?q=x%23y&raw=100%25")
    let parsed = Url.parse(built.to_str())
    assert str.eq(parsed.path, built.path)
    assert str.eq(parsed.query, built.query)
    assert str.eq(parsed.fragment, built.fragment)
    assert str.eq(parsed.query_params().get("raw"), "100%")
    assert str.eq(base.with_query("?").with_fragment("#").to_str(), "https://example.com?#")
    assert str.eq(base.with_query("?").with_fragment("#").with_query("").with_fragment("").to_str(), base.to_str())
    assert str.eq(base.to_str(), "https://example.com")
    assert str.eq(url.form_encode("~* +"), "%7E*+%2B")
    assert str.eq(url.percent_encode_component("~* +"), "~%2A%20%2B")
    assert str.eq(url.form_decode("%2B+%00tail"), "+ %00tail")
    assert str.eq(url.percent_decode("a%00b%2Fc"), "a%00b/c")
    var params = Url.parse("https://example.com/??key=one&=x&%3Fkey=two&flag&eq=a=b").query_params()
    assert params.len() == 5
    assert str.eq(params.get("?key"), "one")
    assert str.eq(params.get(""), "x")
    assert str.eq(params.get("eq"), "a=b")
    params.set("?key", "a+b")
    assert str.eq(params.to_str(), "%3Fkey=a%2Bb&=x&flag=&eq=a%3Db")
    params.clear()
    assert params.is_empty()
    assert str.eq(built.with_query_params(params).query, "")
}

test "v0.5.2: BigInt divide-and-conquer to_str with zero-gap chunks and signs" {
    let ten = BigInt.from_i64(10)
    let p600 = ten.pow(600)
    let s600 = p600.to_str()
    assert str.len(s600) == 601 && s600[0] == 49 && s600[600] == 48
    let gap = p600.add(BigInt.from_i64(42))
    let sgap = gap.to_str()
    assert str.len(sgap) == 601 && sgap[0] == 49 && sgap[598] == 48 && sgap[599] == 52 && sgap[600] == 50
    let neg_gap = gap.negate()
    let sneg = neg_gap.to_str()
    assert str.len(sneg) == 602 && sneg[0] == 45 && sneg[1] == 49 && sneg[600] == 52 && sneg[601] == 50
    let parsed = BigInt.from_str(sgap)
    assert parsed.eq(gap)
    let m1 = p600.sub(BigInt.one())
    let sm1 = m1.to_str()
    assert str.len(sm1) == 600 && sm1[0] == 57 && sm1[599] == 57
}
