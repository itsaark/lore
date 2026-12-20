import json, pathlib
# Fictional sample life shared by the app's debug demo mode and the website.
P={"name":"June","hometown":"Duluth, Minnesota","birthYear":1990,"pronouns":"she","today":"2026-12-20"}
D=[]
def day(key,kind,title,prose,scene,said=None):
    D.append(dict(dayKey=key,kind=kind,title=title,prose=prose,image=f"day-{key}.jpg",scene=scene,transcript=said or prose))
def mem(id,told,precision,start,end,title,prose,scene,said):
    M.append(dict(id=id,toldOn=told,precision=precision,start=start,end=end,title=title,prose=prose,image=f"memory-{id}.jpg",scene=scene,transcript=said))
M=[]
day("2026-12-20","photo","The Last Box",
"June had put off the last box for seven years. It sat in the hall closet with her mother's handwriting on the lid: KITCHEN, MISC.\n\nOn Sunday, with Otis asleep and the rain steady, she finally cut the tape. Inside were the blue mixing bowl, a church cookbook with its spine gone, and forty-one recipe cards held by a rubber band that snapped when she touched it.\n\nWren sorted the cards by how stained they were. The dirtiest, she decided, must be the best. She was right. It was the cardamom bread, and in the corner, in pencil, June's mother had written, \"June likes the end piece.\"\n\nJune read it twice. Then she got out the flour.",
"Old stained handwritten recipe cards fanned on a worn wooden kitchen table beside a chipped blue mixing bowl, rainy window light, a child's small hand reaching for one card",
"Okay, so. It’s Sunday, it’s been raining all day, Otis was down for his nap, and I finally opened the last box. The one in the hall closet. It’s got Mom’s handwriting on the lid, kitchen, misc. I’ve been putting it off for, what, seven years. So I cut the tape, and there’s the blue mixing bowl, and the church cookbook, the spine’s completely gone, and forty-one recipe cards. I counted. The rubber band just snapped when I touched it. And Wren sorted them by how stained they were, because the dirtiest one must be the best one. Which, honestly, correct. It was the cardamom bread. And in the corner, in pencil, Mom wrote, June likes the end piece. I had to read it twice. So, yeah. I got the flour out.")
day("2026-12-19","photo","Snow, Almost",
"The forecast had promised snow, and Wren had slept in her mittens to be ready for it. By seven there was only frost, thin as sugar on the porch rail.\n\nShe was furious for about four minutes. Then she found that the frost would take a fingerprint. She did the whole rail, one print at a time, and signed it at the end.",
"Frost on a wooden porch rail with small child's fingerprints pressed into it, a child's mittened hand at the edge, pale blue dawn light")
day("2026-12-18","photo","Last Day Before Break",
"Wren came home with a paper crown, a bag of unclaimed mittens, and a list of questions for her grandfather. Number one was whether he had ever seen a whale. Number two was whether he had ever been one.\n\nJune wrote them all down. He calls on Sundays.",
"A handmade gold paper crown and a backpack dropped on a hallway bench with small boots below, warm late afternoon light")
day("2026-12-17","photo","Otis Says Boat",
"Otis had eleven words, and on Thursday he found the twelfth. They were at the waterfront, eating crackers in the wind, when a freighter slid out from behind the point.\n\n\"Boat,\" he said, quite calmly, as if he had known it all along and had only been waiting for one worth naming.\n\nJune called her father from the car. He was quiet for a moment. Then he asked what kind.",
"A toddler in a yellow raincoat seen from behind on a grey waterfront, pointing at a distant cargo freighter on the water, overcast Pacific Northwest light",
"He said boat! Otis said boat. We were down at the waterfront, it was freezing, we were eating crackers, and this big freighter came around the point and he just goes, boat. Totally calm. Like he'd been waiting for a good one. So I called Dad from the car, because, you know. Forty years on the ore boats. And he didn't say anything for a second, and then he goes, what kind?")
day("2026-12-16","photo","Soup for Nobody",
"Everyone had a cold, so June made the big pot. By six o'clock nobody could taste anything. They ate it anyway, the four of them in a row on the couch, passing the tissues down the line like a collection plate.",
"A big steaming enamel pot of soup on a stove with four mismatched bowls stacked beside it, dim cosy evening kitchen")
day("2026-12-15","photo","The Good Scissors",
"Theo cut Wren's hair at the kitchen sink with the good scissors. It came out shorter on the left. Wren studied it in the toaster and said it looked like a person who was going somewhere.",
"Sewing scissors, a comb and small curls of brown hair on a towel beside a kitchen sink, morning window light")
day("2026-12-14","photo","Ten Minutes Early",
"For once June was early for pickup. She parked under the bare maple, turned off the engine and did nothing at all for ten minutes. It was the best part of the day, and she wanted it written down that she had noticed.",
"View through a rain-speckled car windscreen at bare maple branches and a small school building, quiet grey afternoon")
day("2026-12-13","photo","Advent, More or Less",
"They lit three candles, though it was arguably the wrong day. Wren blew them out twice so they could be lit again. Otis tried to eat the matchbox. Theo read the long version, doing all the voices, and nobody asked him to stop.",
"Three lit candles in a simple evergreen wreath on a dinner table, crumbs, warm candlelight in a dark room")
day("2026-12-12","painting","The Tree on the Roof",
"The tree was two feet longer than the car. They drove home at twenty miles an hour with Theo's arm out of the window, holding on to a branch, as though that would help.",
"A small car with a large fir tree tied to the roof driving slowly along a wet tree-lined road at dusk, headlights reflecting")
day("2026-12-11","photo","Sixty-One Lights",
"Half of the string was dead, so June and Wren tested each bulb by hand. Sixty-one worked. Wren counted them out loud, and started over every time the phone rang.",
"A tangle of warm vintage string lights glowing on a wooden floor, a child's socked feet beside them")
day("2026-12-10","painting","Fog on the Narrows",
"The bridge had gone. Only the tops of the towers stood above the fog. June pulled over with her coffee to watch them, and was eleven minutes late, and did not say why.",
"A tall suspension bridge with only its towers rising out of thick morning fog over water, pale gold sun")
day("2026-12-09","photo","A Letter to the Tooth",
"The tooth came out in an apple and was then lost in the yard. Wren wrote a letter explaining the situation. It ran to two pages and included a map.",
"A child's hand-drawn crayon treasure map and a bitten red apple on a wooden table, soft daylight")
day("2026-12-08","painting","Walking the Long Way",
"Theo came home early, and the two of them walked the long way around the lake without children, strollers or snacks. They talked about the children the whole way.",
"Two adults seen from behind walking a lakeside path under bare winter trees, late golden light on water")
day("2026-12-07","photo","Night Shift, Kitchen",
"Otis was up at two, and then at four. The second time June gave in and made toast. They ate it on the kitchen floor with the oven light on, two people awake at the wrong end of the night, perfectly content.",
"Buttered toast on a small plate on a kitchen floor at night lit only by the warm oven light, a toddler's bare feet beside it")
day("2026-12-06","photo","Dad Calls on Sundays",
"He called at ten, as he always did. He gave the lake report first: wind out of the northeast, ice in the harbor, two boats at anchor. He had not worked a boat in nine years. June had never once asked him to stop.",
"An old framed photograph of an ore freighter beside a telephone and a cup of black coffee on a windowsill, winter light")
day("2026-12-05","painting","The Market in the Rain",
"They went for leeks and came home with a pineapple. Nobody could say whose idea it was, though Wren was carrying it.",
"A rainy outdoor farmers market with striped awnings, umbrellas, and crates of winter vegetables reflecting on wet pavement")
day("2026-12-04","photo","Forty Cupcakes",
"The class needed twenty-four. June made forty, because the first tray was for learning. Wren iced them all the same blue and called it the ocean.",
"Rows of homemade cupcakes with uneven bright blue icing on a cooling rack, flour-dusted counter")
day("2026-12-03","photo","Library Day",
"Wren got her own card. She signed it very slowly, with her tongue between her teeth, and then asked the librarian how many she was allowed to keep.",
"A tall stack of well-worn children's picture books on a small library table, sunlight through tall windows")
day("2026-12-02","painting","First Frost",
"The garden gave up overnight. June cut the last of the dahlias, blackened at the edges, and put them in water anyway.",
"A frosted garden at sunrise with the last dark red dahlias drooping, pale pink light")
day("2026-12-01","photo","The Height Wall",
"It was the first of the month, so they measured. Wren was up half an inch. Otis would not stand still and went down as \"approximately.\"",
"Pencil height marks on a white door frame, a child's hand holding a pencil against it, soft side light")
day("2026-11-30","painting","Home by Dark",
"They drove back from the coast with sand in everything. Both children were asleep before the first bridge. June and Theo did not turn on the radio.",
"An empty Pacific coast road at dusk beside the sea, headlights, long violet clouds")

mem("bread","2026-12-20","year","1994-01-01","1994-12-31","Flour on the Radio",
"June was four, and the radio was always on. Her mother baked on Saturdays with the sleeves of her good cardigan pushed up, and she turned the dial with floury fingers, so that by spring the station numbers had vanished under a fine white crust.\n\nJune stood on the step stool and was given the end of the dough to look after. She took the job seriously. She sang to it.\n\nWhat she remembers best is not the bread. It is that her mother never once told her to hurry.",
"A 1990s kitchen, a mother in a cardigan and a small girl on a step stool kneading dough together seen from behind, flour in the sunlight, an old radio on the counter",
"So that bread, I was probably four, so, 1994? She always had the radio on. And she'd change the station with flour all over her hands, so you couldn't even read the numbers anymore. I had my step stool. She'd give me the end of the dough and say it was my job to look after it, and I sang to it. I really did. And the thing is, I don't even remember how it tasted. I just remember she never told me to hurry up.")
mem("boats","2026-12-17","year","1998-01-01","1998-12-31","Waving at the Right Boat",
"The summer June was eight, her mother drove her down to the canal whenever her father's boat was due. They would hear it before they saw it. The bridge went up, the horn answered, and seven hundred feet of rust-colored steel slid past, close enough to touch.\n\nSomewhere on that deck was her father. From the pier they all looked alike, so June waved at every man until one of them took off his hat.\n\nYears later he told her that the whole crew used to do it. They all took off their hats. None of them wanted her to have waved at the wrong one.",
"A little girl and her mother seen from behind on a stone pier waving at an enormous rust-red ore freighter passing through a ship canal beneath a steel lift bridge, summer evening light",
"The summer I was eight, so that’d be ’98, Mom used to drive me down to the canal whenever Dad’s boat was due. You’d hear it before you saw it. Then the bridge goes up, and the horn answers, and here’s this seven hundred feet of rust-colored steel going right past you, like, you could practically touch it. And I knew he was on the deck somewhere, but from the pier they all looked the same. So I just waved at everybody until one of them took his hat off. And years later he told me they all did it. The whole crew. They all took their hats off, because nobody wanted me to have waved at the wrong guy.")
mem("car","2026-12-08","year","2006-01-01","2006-12-31","A Car with One Door",
"At sixteen June bought a car for four hundred dollars. Only the passenger door opened. All that winter she climbed in across the seat, and so did everyone she loved.",
"An old small hatchback parked on a snowy hillside street above a great lake at dusk, its passenger door open, warm light inside",
"My first car, I was sixteen, it was four hundred dollars and only the passenger door worked. So everybody had to climb across. Everybody. All winter.")
mem("bus","2026-12-03","year","2008-01-01","2008-12-31","The Bus to Minneapolis",
"Her mother packed sandwiches for a two-and-a-half-hour ride as if June were crossing the country. June was embarrassed, and ate the first one before they had passed the city limits.",
"A long-distance bus leaving a small northern city at early morning, a lone suitcase and figure by the window, golden mist",
"The bus to college. It's two and a half hours, and Mom packed me, like, four sandwiches. I was so embarrassed. I ate one before we were even out of Duluth.")
mem("desk","2026-12-07","year","2013-01-01","2013-12-31","The Night Desk",
"Her first real job was the night desk at a small hospital. She learned that people will tell you almost anything at three in the morning, and that the kindest thing to do is to put down the pen.",
"A quiet hospital reception desk at night with a single lamp glowing, long blue corridor, a woman seated seen from behind",
"My first real job was nights, at the hospital, the front desk. People will tell you anything at three in the morning. I learned to put my pen down.")
mem("umbrella","2026-12-14","year","2016-01-01","2016-12-31","The Wrong Umbrella",
"June left the cafe with the wrong umbrella. Its owner chased her for two blocks in the rain, holding hers, and refusing on principle to open it.\n\nHis name was Theo. He was soaked through. He asked if she would like to go back inside.",
"A man and a woman laughing with umbrellas on a rain-soaked city street at night, cafe windows glowing and reflecting on the pavement",
"I took the wrong umbrella. And this guy runs after me for two blocks, holding mine, in the pouring rain, and he wouldn't open it, because it wasn't his. That was Theo. He was drenched.")
mem("wedding","2026-12-08","year","2018-01-01","2018-12-31","Married on a Tuesday",
"They were married on a Tuesday because the courthouse had an opening at two. Her father wore his one suit. Her mother brought cardamom bread wrapped in a tea towel, and they ate it on the steps, in the sun, with their fingers.",
"A small wedding party of four on sunlit stone courthouse steps sharing a loaf of bread wrapped in a cloth, flowers, spring light",
"We got married on a Tuesday. The courthouse had a two o'clock. Dad wore the suit. And Mom brought the bread in a tea towel and we all just ate it on the steps.")
mem("voicemail","2026-12-20","month","2019-11-01","2019-11-30","Eleven Seconds",
"June's mother died in November of 2019, five months before Wren was born. She had known about the baby. She had already started on a blanket.\n\nWhat was left of her voice was a voicemail eleven seconds long. \"It's only me,\" it began. \"Nothing important.\" She wanted to know if June still had the blue bowl.\n\nJune has played it more times than she could count. It is why she talks to Lore now, most nights, after the dishes. She would like her own children to have more than eleven seconds.",
"A half-finished knitted baby blanket on an armchair by a window, late November light, bare trees outside, an empty cup on the sill",
"Mom died in November, 2019. Five months before Wren was born. She knew about the baby, though. She’d already started a blanket. And what I have left of her voice is one voicemail. It’s eleven seconds. She goes, it’s only me, nothing important, and then she wants to know if I’ve still got the blue bowl. That’s it. I’ve played it more times than I could count. So I guess that’s why I talk to this thing, most nights, after the dishes. I’d like my kids to have more than eleven seconds.")
mem("wren","2026-12-01","month","2020-04-01","2020-04-30","Wren, 4:12 a.m.",
"The hospital was very quiet that spring. Wren arrived at 4:12 in the morning, furious and perfectly well. Through the window, the first birds had already started, and so they had her name.",
"A hospital window at dawn in spring with a swaddled newborn in a bassinet, blossoming branches and small birds outside, soft pink and blue light",
"Wren was born at 4:12 in the morning. It was April 2020, so the whole place was just silent. And she was so mad. And then you could hear the birds, and Theo looked at me, and that was it, that was her name.")
import re
def curl(t):
    t=re.sub(r'(^|[\s(\[])"',r'\1“',t).replace('"','”')
    return re.sub(r"(^|\s)'(?=\d\d\b)",r"\1’",t).replace("'","’")
for x in D+M:
    for k in("title","prose","transcript"): x[k]=curl(x[k])
json.dump(dict(profile=P,days=D,memories=M),open(pathlib.Path(__file__).with_name("life.json"),"w"),indent=1,ensure_ascii=False)
print(len(D),len(M))
