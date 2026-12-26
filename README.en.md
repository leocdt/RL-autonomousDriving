# RL-autonomousDriving

[![Français](https://img.shields.io/badge/Fran%C3%A7ais-6e7681?style=for-the-badge)](README.md)
[![English](https://img.shields.io/badge/English-2f81f7?style=for-the-badge)](README.en.md)

**A car learns to drive entirely by itself, through pure reinforcement learning, in computer-generated cities and
countryside.** It stops at red lights and stop signs, lets pedestrians cross, follows traffic, brakes hard when
a child runs out, overtakes trucks on the highway, then parks: parallel, perpendicular or angled. One version sees the road
only through its cameras. No demonstrations, no imitation: it learned everything
by trial and error, on a laptop's processor.

![A child runs out in the rain: the model brakes hard, then drives on](docs/images/anim_enfant_pluie.webp)

| Stopping at a red light | A deer crosses | Parallel parking |
|---|---|---|
| ![Stopping at a red light](docs/images/anim_feu_rouge.webp) | ![A deer crosses](docs/images/anim_chevreuil.webp) | ![Parallel parking](docs/images/anim_creneau.webp) |

**Contents**: [Results](#results) · [Try it](#try-it) · [How it works](#how-it-works) ·
[Step by step](#what-we-did-step-by-step) · [Limitations](#limitations) · [What we learned](#what-we-learned) ·
[Reproduce](#reproducing-the-training) · [Code](#code-layout)

*Some figures and screenshots have French labels.*

## Results

Everything is measured on **24 maps never seen in training**, without picking the best model on those maps.

**Driving** (3 independent training runs, 500 trips per scenario and per training run):

| Scenario | Our model (v14) | Hand-programmed driver | Controller that ignores the rules |
|---|---|---|---|
| Empty roads | 100% | 100% | 100% |
| Lights and stop signs | **100%** | 100% | 21% |
| Pedestrians | **99.9%** | 100% | 53% |
| Traffic | **100%** | 100% | 62% |
| **Everything at once** | **98.7% ± 0.9** | 99.8% | 9.8% |

**Hazards** (300 trips per training run): share of hazards avoided.

| Situation | Before retraining (v10) | After (v14) | Driver that brakes as hard as possible |
|---|---|---|---|
| Child or animal, braking is enough | 36% | **98.7% ± 1.8** | 100% |
| The same, appearing too late to be sure of stopping | 36% | **70% ± 2.4** | 73% |
| On a slippery road | 36% | **98.2% ± 1.5** | 99.9% |
| Badly parked car sticking out into the lane | 0% | **99.0% ± 0.6** | (braking is no use) |

The earlier 36% is luck: a driver that cannot see the obstacle already avoids 34% of them.

**Parking** (1,000 attempts per row, two training runs):

| Manoeuvre | Ideal spots | Realistic car park (crooked neighbours, tight spots) |
|---|---|---|
| Angled | 99.9 to 100% | 98.5 to 98.8% |
| Parallel | 85.8 to 86.3% | 85.0 to 85.3% |
| Perpendicular | 91.9 to 92.5% | 82.6 to 84.1% |

**Driving by sight** (a separate model, one seed, 200 trips per scenario): it receives only two small images, its
speedometer, its steering angle and a GPS accurate to 0.3 m. No lidar, no traffic light state, no pedestrian or car positions.

| Scenario | Camera | Lidar and exact sensors (v14) |
|---|---|---|
| Empty roads | 100% | 100% |
| Lights and stop signs | **99.0%** | 100% |
| Pedestrians | **97.0%** | 99.9% |
| Traffic | **100%** | 100% |
| Everything at once | **93.5%** | 98.7% |
| Everything at once, at night | 90.5% | (lidar does not mind the dark) |
| Everything at once, fog | 96.5% | |
| Child or animal running out: avoided | 97% | 98.7% |

**Junctions without lights** (a separate model, one seed, 240 to 300 trips per cell): stop or slow down, look, decide.

| Scenario | “Priorities” model | Scripted driver that waits | The same, without looking | v14 |
|---|---|---|---|---|
| Stop signs, yield signs, left turns | **97.7%** | 94.3% | 75.3% | 73.7% |
| The same, very dense traffic | **94.0%** | 89.3% | 53.7% | 48.3% |

It picks its gaps better than the scripted driver. It also keeps what v14 could already do:
99.7 to 100% on the five scenarios of the first table, 99.5% of hazards avoided.

**Highway** (a separate model, one seed, 192 trips of 3 km per scenario): overtaking or not, at the right time.

| Scenario | Our model | Cautious programmed driver |
|---|---|---|
| Light traffic | **99.5%**, 126 km/h, 3.5 overtakes | 96.9%, 110 km/h, 1.8 overtakes |
| Dense traffic | **99.0%**, 116 km/h, 8.2 overtakes | 92.2%, 97 km/h, 2.5 overtakes |
| Merging | **97.9%**, 116 km/h | 82.8%, 91 km/h |
| Taking the exit | 94.8%, 117 km/h | 98.4%, 97 km/h |

**Does it look before overtaking?** It is behind a truck, and a car is coming up on the left 36 km/h faster than it is:

| The car arrives in | It pulls out before the car | It forces the car to brake hard |
|---|---|---|
| 1 to 3.5 s | **0%**: it lets the car pass, then overtakes | 0% |
| 5 s or more | 100% | 0% |

It drives faster than the programmed driver and merges better: **not a single collision in 1,152 merges**. It is slightly worse at taking its exit, especially when someone is driving
alongside it in the right lane.

**Taxi across a region** (random rides of 5 km and 10 minutes on average, dense traffic and crowds): **50 successful rides out of 56**, 274 km, including 15 out of 19 when the trip uses the highway. These 56 rides were not used for any fix.

## Try it

You need Python 3.11 or later, and Godot 4.8 for the 3D display. The trained models are in the repository: nothing to retrain.

```bash
git clone https://github.com/leocdt/RL-autonomousDriving.git
cd RL-autonomousDriving
python3 -m venv .venv
.venv/bin/pip install torch --index-url https://download.pytorch.org/whl/cpu
.venv/bin/pip install -e ".[dev]"

# Godot 4.8 for Linux x86_64 (other systems: https://godotengine.org/download/archive/4.8-stable/)
mkdir -p tools && cd tools
curl -LO https://github.com/godotengine/godot/releases/download/4.8-stable/Godot_v4.8-stable_linux.x86_64.zip
unzip Godot_v4.8-stable_linux.x86_64.zip && mv Godot_v4.8-stable_linux.x86_64 godot && rm Godot_v4.8-stable_linux.x86_64.zip
cd ..

./lancer.sh
```

![Launcher menu](docs/images/launcher_menu_en.png)

The **Français / English** buttons at the top of the menu switch the language of the launcher and of the runs; the choice is remembered.

You choose the task (drive, park, drive **then** park, or **taxi**), the setting (city, countryside or highway), traffic, crowds, hazards,
time of day and weather. You also choose **who drives**: the lidar model, its version that negotiates priorities, the camera model, or
the old lidar model for comparison. (On the very first launch, the camera model
takes about twenty seconds to start: its renderer is being compiled.) The model drives **live**; the run is shown as it is, successful or not.

| Key | Effect |
|---|---|
| `E` `F` `V` `O` | **trigger a hazard**: child or animal, car in front braking hard, badly parked car, amber light |
| `1` to `5` | cameras: chase, top, orbit, cinema, driver |
| `L` | show or hide what the model perceives and decides |
| `B` | **open the brain**: see its neurons, switch some off with a click (`6` to `9`), then `C` to compare with the intact brain |
| `Y` | camera model: show or hide **what the car sees** |
| `G` `S` | automatic slow motion on hazards, sound |
| `P` | save the run to replay it from the menu |
| `N` `R` `Esc` | new run, replay, menu |

The “decisions” panel shows the real effect of each cause: at every moment, the network is asked again what it would do
**without** the light, **without** the pedestrians or **without** the cars, and the difference is displayed.

![The model's decisions in very dense traffic](docs/images/launcher_decisions.png)

## How it works

![Architecture](docs/images/fig_architecture.png)

**The key idea: training does not happen in 3D.** The car learns in a top-down simulation, written in
numpy, which runs 256 cars in parallel without displaying anything. One hour of computing simulates 1,700 to
2,000 hours of driving. The 3D side (Godot) only shows the result: it contains no driving logic.

### The world

![Procedural maps](docs/images/galerie_cartes.png)

Each map comes from a single number: a city (a warped street grid) or countryside (winding roads), with its lights,
stop signs, pedestrian crossings, speed limits and scenery. Training uses 96 maps, testing another 24.
A classic route computation (Dijkstra) plays the role of the GPS: **RL handles the steering, the speed and the rules**.
In 3D, everything is generated by code too: buildings, cars, pedestrians, animals, cockpit. No downloaded models or textures.

### What the agent sees, and what it does

- **It sees** 112 numbers, not an image (the camera model is described [below](#12-driving-by-sight)): its speed, its position in the lane, the next 60 metres of the route, a
  32-ray lidar, the next light or stop sign, the next pedestrian crossing, the three nearest pedestrians, the car in
  front, any obstacle that has appeared on the road, the grip.
- **It decides** two numbers every 0.4 s: the steering angle and the target speed. Part of the speed range
  means “stop”.

### What it is rewarded for

| Event | Reward |
|---|---|
| Making progress along the route, at a speed that allows stopping in time | + 0.1 per metre |
| Obeying a rule that required a stop (red light, stop sign, pedestrian) | + 2 |
| Arriving | + 5 |
| Too fast, off-centre, jerky | small penalties |
| Running a light, ignoring a stop sign, failing to yield, leaving the road, collision with a car | − 3, end of trip |
| Staying stuck for no reason | − 5, end of trip |
| Hitting a child or animal that ran out | − 5, and more if the impact is fast, end of trip |
| Hitting a pedestrian on a crossing | − 10, end of trip |

### The algorithm

PPO, an actor-critic algorithm, written by hand in PyTorch ([`rl/ppo.py`](src/autodrive/rl/ppo.py), 500 lines). Two small networks
(2 layers of 256 neurons): one chooses the action, the other estimates the value of the situation. The action is drawn from a
Beta distribution. Learning follows a **curriculum**: short and easy situations first, then increasingly complete ones.

## What we did, step by step

The details, with every dead end, are in the [logbook](docs/journal.md) (in French).

### 1. Driving

The first version learned… not to move. An accident cost − 10, so standing still was the safest option. With an accident
at − 3 and being stuck punished more than an accident, the agent follows its route on unknown maps, **100% arrivals after
15 minutes of training**.

### 2. Adding the rules: failure

Lights, stop signs, pedestrians and traffic added all at once: **10% success**, no better than a controller that ignores the rules. The agent
had learned to follow a car, but it completely ignored traffic lights.

### 3. A dozen failed attempts

Longer horizon, speed penalty, shorter red lights, starting right in front of a light, braking bonus: never a reliable
stop, and up to 64% of lights run. A badly bounded penalty even taught the agent to leave the road on purpose, to get it over with
sooner.

To understand why, we had **scripted drivers** drive under the same reward: one that stops at red, one that
slows down, one that charges through.

![Reward landscape](docs/images/fig_paysage_recompense.png)

Stopping does pay twice as much. So the reward was correct. But between “charging through” and “slowing down” there was almost no
difference: **nothing guided the agent towards a complete stop**, which it never discovered by chance.

### 4. The breakthrough

A minimal test (one very short situation, learned from scratch) proved that PPO could learn to stop. Four
ingredients together unlocked the real problem:

1. the agent chooses a **target speed** with a “stop” zone, and decides every 0.4 s instead of 0.1 s;
2. **short episodes** that start in front of a light, then further and further away;
3. an **immediate bonus** when the rule is obeyed;
4. learning lights **at the same time** as driving. A policy that already knows how to drive fast never discovers stopping.

![Rate of lights run across attempts](docs/images/fig_feux_tentatives.png)

Lights run drop from 22-30% to 2-4% within one million decisions.

### 5. The full scenario, and a cheating agent

The same recipe works for stop signs, pedestrians and traffic. Three discoveries from looking at failures one by one:

- **The agent was exploiting a loophole.** It stopped just before the zone where the stop is validated, where waiting cost nothing.
  Making the rule consistent was enough.
- **It stopped 17 m from the lights.** The success rate did not show it, the 3D view did. Fixed: 2 to 3 m for v10.
- **It drove through amber.** Our simulation always allowed it, the French highway code does not. With the real, stricter rule,
  running lights disappeared.

**Result: 98.5% ± 0.1** in the full scenario (v10, 40 million decisions, 2 h 30 of computing per training run).

### 6. Parking

![Parking scenes](docs/images/parking_scenes.png)

This is a second network, with reverse gear and a 48-ray lidar. Starting from far away, it never discovered parallel parking. So we
had it start **in the middle of the manoeuvre**, then earlier and earlier: it learned to reverse at an angle, straighten up and
align itself.

### 7. The 3D view and the launcher

The launcher's world is richer than the training one: oncoming cars and cars at junctions, crowds, spots along the
streets. It revealed two flaws that the evaluations did not show:

- in very dense traffic, 10% failures, mostly low-speed bumps in queues;
- parallel parking, at 93% in the training street (6 m wide), dropped to **0% in an 8 m street**. It had learned the position
  of the opposite kerb by heart.

For “drive, then park”, a small programmed supervisor brings the car to the spot, then hands over from the
driving network to the parking network.

### 8. Hazards

A child or an animal dashes out at the last moment, with nothing to announce it. A badly parked car sticks out. The one in front
slams on the brakes. The road is slippery. **v10 did no better than chance**, which is normal: it had never seen any of this.

On complete trips, it learned almost nothing, because hazards are too rare there. The cure was the same as for the lights:
90% short episodes, started just before the event. The rules already learned remained intact.

### 9. Realistic car parks

Neighbours that are offset, crooked or sticking out, a car in front, behind, both or neither, streets 5.6 to 9 m wide. After
retraining, realistic parallel parking goes from **31 to 85%**.

### 10. All together, live

Results in the launcher's full world, on scenarios drawn in sequence, with no selection:

| Scenario | Success |
|---|---|
| Lidar model: city, dense traffic | 60 / 60 |
| Drive then parallel park | 60 / 60 |
| Drive then angled park | 60 / 60 |
| Drive then perpendicular park | 54 / 60 |
| City, rare hazards, rain | 59 / 60 |
| Countryside, rare hazards | 54 / 60 |
| City, rare hazards, fog (measured with v14) | 38 / 40 |
| City, frequent hazards (v14) | 64 / 80 (23 / 60 with v10) |
| Countryside, frequent hazards (v14) | 63 / 80 |
| “Priorities” model, dense traffic | 59 / 60 |
| “Priorities” model, drive then park: parallel, angled, perpendicular | 23 / 24, 23 / 24, 19 / 24 |
| “Priorities” model, rare hazards, rain | 84 / 90 |
| Camera model, dense traffic | 53 / 60 |
| Camera model, drive then park: parallel, angled, perpendicular | 20 / 24, 20 / 24, 16 / 24 |
| Camera model, rare hazards (earlier version, less smooth steering) | 35 / 40 |

![Driver's view: a deer on the road](docs/images/launcher_animal.png)

### 11. Opening the brain

The driving network has 512 hidden neurons. What do they do? We measured each one's share in the decision when a light, a pedestrian
or a bend appears. **It organised itself into three families**: stopping at a line (lights and stop signs), avoiding what is
ahead (pedestrians, cars, hazards), turning. Nobody asked it to, and these families are found in all three
independent training runs.

A network trained separately can organise itself differently: in the “priorities” model, hazards and priorities share the traffic light neurons.

To check that these neurons really are the cause, we switch them off and let it drive, on the test maps:

| 20 neurons switched off out of 512 | Empty roads | Lights and stop signs | Pedestrians | Hazards |
|---|---|---|---|---|
| none | 99% | 99% | 99% | 93% |
| “lights and stops” zone | 99% | **18%** | 98% | 39% |
| “pedestrians, cars, hazards” zone | 99% | 99% | **71%** | **5%** |
| “steering” zone | 84% | 81% | 85% | 79% |
| 20 at random (control) | 99% | 98% | 98% | 91% |

![Lights zone switched off: it aims for 17 km/h; intact, it would aim for a stop](docs/images/anim_cerveau.webp)

There is no “red light neuron”: lights and stop signs share the same ones. And steering is spread throughout the network:
switching off 20 neurons hampers it without paralysing it. In the launcher, with the `B` key, you can switch off a zone mid-run.

### 12. Driving by sight

Until now, the agent *read* “red light”. A new model, trained from scratch, has to **see** it: two images of 80 × 40 pixels
(a 115° wide angle and a 33° long range), its speed, its steering, the GPS and the memory of its last stop.

![Two pedestrians cross: bottom right, the two images the network receives](docs/images/anim_yeux.webp)

- **A home-made renderer.** Godot is too slow for training: a small compiled renderer draws the same world,
  about 10,000 double views per second per core, at night and in fog too.
- **Still pure RL.** PPO, without demonstrations and without copying v14. During training, only the network that *scores* knows the
  exact situation. The one that *drives* has only its images, and the former is no longer used afterwards.
- **Stopping at a light it sees** came within one million decisions. **Pedestrians** took most of the work, and the cause was never
  the algorithm: they were 2 pixels wide, then it met too few of them, then they left the image when the car
  was stopped at the crossing.
- **Brake lights**: in queues, it touched the car in front 6 times out of 100. The other cars did not light their brake
  lights in its images. Once lit, **without retraining**, 0.5 times out of 100: it already knew that bright red means “stop”.
- **A little randomness**: at a stop sign, it sometimes never set off again, because a stopped car sees the same image again and makes the same
  decision again. PPO learns a distribution, not a value: drawing the speed from that distribution, as in training, removed these deadlocks.

### 13. Stop, look, decide

At a junction without lights, cars come from both sides without waiting for us, sometimes hidden by a building. At a **stop sign**,
the agent must stop, look, then decide. At a **yield sign**, slow down, and stop only if someone is coming.

![At the stop sign: it waits for the car with priority to pass, then crosses](docs/images/anim_stop.webp)

- **Fine-tuning v14 failed**: a policy that already knows how to drive never tries waiting long enough to discover that it pays.
  We had to start from scratch.
- **The physical penalty was too vague**: pulling out at the wrong time was punished only 54% of the time, because the other car often brakes. In
  training, pulling out without enough room is therefore always a fault. The evaluation keeps the physical criterion.
- **Its habits**: at a stop sign, still for 1.7 s at 2.5 m from the line even when the way is clear, then it sets off; if a car is coming, it
  waits as long as needed (20 s on average). At a yield sign, it goes through at 14 km/h without stopping if the way is clear.
- **It cheated at stop signs**: the simulation validated any pass below 1.8 km/h, and it brushed a stop at 1.4 km/h for 0.3 s. The
  rule now requires almost one second standing still near the line.
- **Another cheat**: with hazards, it had learned to *accelerate* to get past before the child. It worked often enough
  for the success rate to say nothing about it. A strict rule in training fixed it.

### 14. The highway

Two or three lanes, trucks at 85 km/h, slow cars, and speeding cars at 160 appearing in the mirror. The others overtake too.
It has to merge, overtake when the gap is right, move back over, then take its exit.

![Highway: the left lane is occupied, it waits; the gap turns green, it overtakes the truck](docs/images/anim_autoroute.webp)

- **100% success, and not a single overtake.** That was the first model: it stayed behind trucks with the left lane free. Overtaking requires three
  seconds of consistent actions before any reward, and it never discovered it.
- **The breakthrough**: starts in the middle of an overtake, and an immediate signal when it moves towards a faster lane. It then overtakes within two seconds.
- **Looking**: moving in front of someone who has to brake hard is a fault. It learned by itself to wait for the car to pass.
- **It saw poorly at close range**: distance to other cars was given on a 180 m scale. “The truck still overlaps me by 3 m” and “it is 3 m past” looked alike, and it
  moved over too early when merging. A fine close-range measurement and exercises next to a truck removed these collisions (32 in 1,152 merges before, none after).
- **In 3D**, the gap is drawn on the ground, green or red. It is a computation for us: the network does not receive it.

### 15. Large regions, and a taxi

Two cities, a countryside and a highway with three interchanges, connected in a single 5 km map. You click where the passenger is waiting, then where they are going. The car
finds its route, picks them up and takes them there.

![Taxi: the passenger gets in, the map of the region, the highway, then they pay by card and wave](docs/images/anim_taxi.webp)

- **Two models take turns on the move**: “Priorities” on the roads, the highway model on the highway. The handover happens on the ramp, at the same
  position and the same speed. The route and the two stops are programmed, the driving is not.
- **No retraining for the roads**: the region is one big graph, and the models drive on it as on their small maps.
- **A trip ten times longer shows ten times more flaws**, and many were not in the network. Following each failure one by one: it cut across
  oncoming traffic when turning left from a priority road, because **nothing told it about the situation**. Once informed, without retraining, it yields in 97.4% of
  cases. Programmed cars blocked one another out of politeness. And stopping for a customer was judged like a stop sign, to the nearest centimetre.
- `M` key: the whole region in full screen. The passenger gets in and out through a real door, and pays for the ride by card.

### 16. Smooth steering

Nobody had noticed it in the success rates: on straight roads, the car constantly corrected left then right. The cause: a small needless
steering movement cost 0.002 points, moving forward earned 0.4. With a real cost and a short retraining, without starting from scratch:

| Steering jerks per km, in traffic | Before | After |
|---|---|---|
| Lidar model | 4.5 | **0.6** |
| “Priorities” model | 3.1 | **0.9** |
| Camera model | 40.6 | **2.7** |

A jerk: the wheels change side and lateral acceleration varies by more than 1 m/s² within 0.2 seconds (`scripts/steer_eval.py`).

- **A side effect**: the lidar model started stopping 10 cm too far from stop signs for the stop to count, and waited forever. The rule tolerated this
  waiting without punishing it. A margin in training (4.5 m required, 6 m when measured) solved the problem.
- **The launcher's lidar model is therefore more recent than v14**: 100% on the first four scenarios, 99.0% on “everything at once”, 99.3% of hazards avoided (a single
  seed). The tables at the beginning describe v14, measured on three.

## Limitations

- **This is a simplified simulation.** The lidar model directly reads the light's state and the pedestrians' positions. The camera model
  sees them, but in simple, flawless images, with a GPS accurate to 0.3 m. Neither transfers as is to a real vehicle.
- **The camera drives less well than the lidar**, especially around pedestrians (97%) and at night (90.5% on the full scenario). In the launcher,
  in a dense city: 53 successful trips out of 60. With a GPS accurate only to 1 m, 90.5%.
- **It does not choose where to stop to park**: it cannot see which spot we want. The supervisor slows it down in front, then the
  parking model, using lidar, does the manoeuvre.
- **Long trips remain fragile**: one taxi ride in nine fails (5 km on average): a failure to yield, a missed exit, more rarely a collision. And if it misses an exit, it does not recompute the route like a real GPS: the ride is lost.
- **On the highway, it receives the positions of neighbouring cars**, like a perfect radar. Nothing is hidden from it by a truck.
- **Camera, priorities and highway models: a single seed each.** Their results are less certain than those of v14.
- **Very noisy sensors**: v10 drops to 69% success with errors of 2 to 4 m.
- **It brakes but is no better at swerving.** When it is too late to stop, it does no better than braking as hard as possible.
- **It sometimes gets stuck** in front of a motionless pedestrian, when a badly parked car is right behind them.
- **Perpendicular parking in a very narrow spot**: 6% success below 2.8 m, 100% above 3.6 m.
- **Parallel parking when arriving before the spot**: 0%. It must have driven past it; the launcher always presents it from the right side.
- **Stopping a little early at lights**: 5 m before the line for v14, against 2 to 3 m for v10.
- **The reward contains human knowledge** (stopping zones, rule bonuses). It is not imitation, but it is
  not learning from nothing either.

## What we learned

1. **Computing power was not the problem.** Everything fits in about 77 hours of computing on a laptop, failures included.
   The difficulties came from the formulation.
2. **Check the reward before blaming the algorithm**, by having scripted drivers drive under it.
3. **The order of learning matters** as much as the reward.
4. **The agent exploits every inconsistency in the rules**, and its errors reveal the holes in the specification.
5. **The success rate is not enough**: it was by watching the car that we saw the stops at 17 m, the acceleration in front of a
   child, and the trembling steering. A first highway model succeeded at everything, without ever overtaking anyone.
6. **A model can only handle what it has seen**: street width, queues and hazards showed it three times.
7. **Check that the network can see** what it is asked to see. Even with the right answers, the first camera network could not
   make out a pedestrian.
8. **A single seed proves nothing.** A gain of “+ 12 points” measured once was not significant over three training runs.

## Reproducing the training

```bash
# evaluate the provided models
.venv/bin/python -m autodrive.evaluate runs/rl_v14_s1/final_14M.pt              # 5 scenarios, test maps
.venv/bin/python scripts/hazard_eval.py runs/rl_v14_s1/final_14M.pt             # hazards
.venv/bin/python scripts/parking_realism_eval.py runs/park_v5_s2/final_30M.pt   # parking
.venv/bin/python scripts/eval_live.py route --traffic 2 --crowd 2               # the launcher's world
.venv/bin/python scripts/brain_map.py runs/rl_v14_s1/final_14M.pt               # which neurons do what
.venv/bin/python scripts/brain_eval.py runs/rl_v14_s1/final_14M.pt              # driving with a zone switched off
.venv/bin/python scripts/vision_eval.py runs/yeux/final.pt 200                  # camera model
.venv/bin/python scripts/cross_eval.py runs/priorites/final.pt 300              # stop and yield signs
.venv/bin/python scripts/highway_eval.py runs/autoroute/final.pt                # highway, and the gap test
.venv/bin/python scripts/ride_eval.py 24                                        # random taxi rides
.venv/bin/python -m pytest -q                                                   # 120 tests
```

<details>
<summary><b>Training commands</b></summary>

```bash
# driving v10: 40 M decisions, 2 h 30 on 8 cores (same options with --seed 2 and 3)
.venv/bin/python -m autodrive.train --run-name rl_v10_s1 --seed 1 --dist beta --total-steps 40000000 \
    --gamma 0.99 --ent-coef 0.005 --curriculum --curriculum-start 1 --no-norm-obs \
    --env action_mode=speed --env stop_zone=0.4 --env action_repeat=4 --env speed_gain=3.0 \
    --env zone_approach=true --env obs_fine_dist=true --env yellow_rule=true

# driving v14: starts from an already trained model and adds hazards
# (the published model went through an intermediate step, v13, without badly parked cars or slippery roads)
.venv/bin/python -m autodrive.train --run-name rl_v14 --init-from runs/rl_v10_s1/final_40M.pt --dist beta \
    --total-steps 25000000 --gamma 0.99 --ent-coef 0.005 --no-norm-obs --lr 0.0002 --critic-warmup 4 \
    --env action_mode=speed --env stop_zone=0.4 --env action_repeat=4 --env speed_gain=3.0 \
    --env zone_approach=true --env obs_fine_dist=true --env yellow_rule=true \
    --env obs_hazard=true --env obs_extra=true --env hazard_prob=0.8 --env hazard_start=0.9 \
    --env "hazard_gap=[40.0,180.0]" --env "hazard_brake=[3.0,8.0]" --env hazard_hard=0.2 --env hazard_parked=0.35 \
    --env lead_panic=0.015 --env oncoming=0.6 --env wet_prob=0.5 --env obs_noise=0.4 \
    --env traffic_max=5 --env ped_prob=0.6 --env traffic_prob=0.6

# priorities: start from scratch with stop and yield signs (40 M, 4 h)...
.venv/bin/python -m autodrive.train --run-name rl_v16 --dist beta --total-steps 40000000 \
    --gamma 0.99 --ent-coef 0.005 --no-norm-obs --curriculum --curriculum-start 1 \
    --env action_mode=speed --env stop_zone=0.4 --env action_repeat=4 --env speed_gain=3.0 \
    --env zone_approach=true --env obs_fine_dist=true --env yellow_rule=true --env obs_hazard=true --env obs_extra=true \
    --env max_off_route=4.0 --env cross=true --env obs_cross=true --env cross_zone=true --env cross_strict=true --env traffic_max=5
# ... then add hazards (the published model did it in four stages, v17 to v20; `hazard_strict` only came in v19, `stop_still` in v20)
.venv/bin/python -m autodrive.train --run-name rl_v19 --init-from runs/rl_v16/latest.pt --dist beta --total-steps 24000000 \
    --gamma 0.99 --ent-coef 0.005 --no-norm-obs --lr 0.0003 --critic-warmup 4 \
    --env action_mode=speed --env stop_zone=0.4 --env action_repeat=4 --env speed_gain=3.0 \
    --env zone_approach=true --env obs_fine_dist=true --env yellow_rule=true --env obs_hazard=true --env obs_extra=true \
    --env hazard_prob=0.8 --env hazard_start=0.8 --env "hazard_gap=[40.0,180.0]" --env "hazard_brake=[3.0,8.0]" \
    --env hazard_hard=0.2 --env hazard_parked=0.35 --env hazard_strict=true --env lead_panic=0.015 --env oncoming=0.6 \
    --env wet_prob=0.5 --env obs_noise=0.4 --env traffic_max=5 --env ped_prob=0.6 --env traffic_prob=0.6 \
    --env max_off_route=4.0 --env cross=true --env obs_cross=true --env cross_zone=true --env cross_strict=true \
    --env cross_start=0.3 --env cross_close=0.2 --env "cross_flow=[0.05,0.3]" --env stop_still=0.8

# camera: from scratch to the full scenario (8 processes, 1,350 decisions/s), then night, fog and hazards
.venv/bin/python -m autodrive.rl.vision --run-name yeux_a --train-seeds 0:72 --max-hours 2 --lr 0.0003 --lr-end 0.15 \
    --env oncoming=0.3 --env traffic_max=5 --env obs_hazard=true --env obs_extra=true --env drill_share=0.45
.venv/bin/python -m autodrive.rl.vision --run-name yeux_b --train-seeds 0:72 --init-from runs/yeux_a/latest.pt --max-hours 6 \
    --lr 0.0005 --night 0.2 --fog 0.1 --critic-warmup 3 --env drill_share=0.4 --env drill_idle=0.3 --env stuck_s=10.0 \
    --env "event_dist=[2.0,45.0]" --env event_speed=0.8 --env oncoming=0.4 --env traffic_max=5 \
    --env obs_hazard=true --env obs_extra=true --env hazard_prob=0.6 --env hazard_start=0.35 --env hazard_strict=true \
    --env "hazard_gap=[50.0,220.0]" --env "hazard_brake=[3.0,7.0]" --env hazard_hard=0.1 --env hazard_parked=0.3 --env lead_panic=0.008 \
    --gps-noise 0.3 --env drill_cw=0.6 --env drill_queue=0.65 --env stop_hold=8.0 --env traffic_tight=0.35 \
    --env stop_still=1.0 --env stop_vague=true
# (the published model followed this path in seven stages, as the fixes described in the logbook were made)

# highway: learn to overtake, then focus on merging, exits, rain and fog
.venv/bin/python -m autodrive.train --env-name highway --run-name route_v3 --dist beta --gamma 0.995 --ent-coef 0.003 --no-norm-obs \
    --curriculum --curriculum-start 3 --total-steps 15000000 --env strict=true --env panic=0.004 --env drill=0.5 --env w_lane=1.5
.venv/bin/python -m autodrive.train --env-name highway --run-name route_v5 --init-from runs/route_v3/latest.pt --dist beta --gamma 0.995 \
    --ent-coef 0.002 --no-norm-obs --lr 0.0002 --critic-warmup 3 --total-steps 20000000 --env strict=true --env panic=0.004 --env drill=0.3 \
    --env w_lane=1.5 --env r_fault=-8 --env exit=0.5 --env entry=0.4 --env wet=0.2 --env fog=0.12 --env noise=0.4 --env "density=[0.25,1.0]"

# parking: initial training, then realistic car parks
.venv/bin/python -m autodrive.train --env-name parking --run-name park_v2 --total-steps 40000000 --curriculum
.venv/bin/python -m autodrive.train --env-name parking --run-name park_v5 --init-from runs/park_v2/latest.pt \
    --total-steps 30000000 --lr 0.0002 --curriculum --curriculum-start 4 --env messy=0.8

# clean stop after 8 h, can be resumed with --resume runs/<name>/latest.pt
.venv/bin/python -m autodrive.train ... --max-hours 8
```
The other training runs mentioned in the logbook are not in the repository; the final evaluations are in `runs/final_eval/`.
</details>

## Code layout

| Folder | Role |
|---|---|
| `src/autodrive/world/` | procedural maps: roads, lanes, signs and lights, scenery, large regions and routes |
| `src/autodrive/sim/` | vectorised simulation: vehicle, lidar, camera, pedestrians, priority junctions, highway, traffic, hazards, driving, parking |
| `src/autodrive/rl/` | PPO, PPO on images (`vision.py`), and cloning of the expert (for comparison only, not used by our models) |
| `src/autodrive/live/` | launcher engine: full traffic, crowds, explanation of decisions, taxi |
| `src/autodrive/` | training, evaluation, reference drivers, export to 3D |
| `viewer/` | launcher and 3D viewer (Godot 4), details in [`viewer/README.md`](viewer/README.md) (in French) |
| `scripts/`, `tests/` | measurements and figures, automated tests |
| `runs/` | the launcher's seven models and their evaluations |

**Going further** (in French): [logbook](docs/journal.md) · [literature review](docs/recherche_rl.md) (83 references)

## Licence

[MIT](LICENSE). End-of-year project, reinforcement learning course.
