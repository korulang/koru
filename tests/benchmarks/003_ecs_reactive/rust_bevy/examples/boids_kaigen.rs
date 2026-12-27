// cargo run --locked --release --example boids_kaigen -- 1000000 100 serial
// Replace serial with parallel for Bevy's compute pool. Append dump for
// untimed motion verification against Koru's boids_kaigen_dump export.
use bevy_ecs::{prelude::*, schedule::ExecutorKind};
use bevy_tasks::{ComputeTaskPool, TaskPool};
use glam::Vec3;
use std::time::Instant;

const DT: f32 = 1.0 / 60.0;
const BUCKETS: usize = 8192;

#[derive(Component)]
struct Position(Vec3);
#[derive(Component)]
struct Forward(Vec3);
#[derive(Component)]
struct Cell(usize);

#[derive(Default, Clone)]
struct Bucket {
    count: usize,
    alignment: Vec3,
    sum: Vec3,
    first: Vec3,
    target: usize,
    distance: f32,
}

#[derive(Resource)]
struct Grid(Vec<Bucket>);

#[derive(Resource, Default)]
struct Actors {
    frame: usize,
    targets: [Vec3; 2],
    obstacle: Vec3,
}

fn spawn(i: usize) -> (Position, Forward, Cell) {
    let axis = |a, b| ((i * a + b) % 255usize) as f32 - 127.0;
    let dir = Vec3::new(axis(73, 29), axis(149, 61), axis(211, 97)).normalize_or_zero();
    (Position(Vec3::splat(128.0) + dir * 90.0), Forward(dir), Cell(0))
}

fn prepare(mut actors: ResMut<Actors>, mut grid: ResMut<Grid>) {
    let f = actors.frame as f32;
    let orbit = |r: f32, a: f32, y| Vec3::new(128.0 + r * a.cos(), y, 128.0 + r * a.sin());
    actors.targets = [orbit(80.0, f * 0.011, 128.0), orbit(55.0, f * 0.019 + 2.4, 160.0)];
    actors.obstacle = orbit(95.0, f * 0.0087 + 4.0, 128.0);
    actors.frame += 1;
    grid.0.fill(Bucket::default());
}

// One stable table, no structural changes. The first arrival, capped sums
// and float addition order make this pass inherently ordered in this test.
fn scatter(mut fish: Query<(&Position, &Forward, &mut Cell)>, mut grid: ResMut<Grid>) {
    let buckets = &mut grid.0;
    for (p, v, mut cell) in &mut fish {
        let q = (p.0 / 8.0).as_i64vec3();
        let hash = q.x * 73856093 + q.y * 19349663 + q.z * 83492791;
        let index = hash as usize & (BUCKETS - 1);
        cell.0 = index;
        let b = &mut buckets[index];
        b.count += 1;
        if b.count > 256 { continue; }
        if b.count == 1 { b.first = p.0; }
        b.alignment += v.0;
        b.sum += p.0;
    }
}

fn resolve(mut grid: ResMut<Grid>, actors: Res<Actors>) {
    let [a, b] = actors.targets;
    for cell in &mut grid.0 {
        if cell.count == 0 { continue; }
        cell.target = usize::from(b.distance_squared(cell.first) < a.distance_squared(cell.first));
        cell.distance = actors.obstacle.distance(cell.first);
    }
}

// The published f32 workload uses two distinct rounding rules.
fn scaled(v: Vec3, weight: f32) -> Vec3 {
    let length = v.length();
    if length > 0.0001 { v * (weight / length) } else { Vec3::ZERO }
}

fn unit(v: Vec3, fallback: Vec3) -> Vec3 {
    let length = v.length();
    if length > 0.0001 { v / length } else { fallback }
}

fn steer<const PARALLEL: bool>(
    mut fish: Query<(&mut Position, &mut Forward, &Cell)>,
    grid: Res<Grid>,
    actors: Res<Actors>,
) {
    let update = |(mut pos, mut forward, cell): (Mut<Position>, Mut<Forward>, &Cell)| {
        let b = &grid.0[cell.0];
        let (p, v) = (pos.0, forward.0);
        let goal = if b.distance < 30.0 {
            let away = p - actors.obstacle;
            if away.length() > 0.0001 {
                actors.obstacle + scaled(away, 1.0) * 30.0 - p
            } else {
                Vec3::ZERO
            }
        } else {
            let n = b.count.min(256) as f32;
            let align = scaled(b.alignment * n.recip() - v, 1.0);
            let separate = scaled(p * n - b.sum, 1.0);
            let target = scaled(actors.targets[b.target] - p, 2.0);
            unit(align + separate + target, v)
        };
        let h = v + (goal - v) * DT;
        forward.0 = unit(h, h);
        pos.0 += forward.0 * (25.0 * DT);
    };
    if PARALLEL {
        fish.par_iter_mut().for_each(update);
    } else {
        fish.iter_mut().for_each(update);
    }
}

fn main() {
    let mut args = std::env::args().skip(1);
    let entities: usize = args.next().unwrap().parse().unwrap();
    let frames: usize = args.next().unwrap().parse().unwrap();
    let mode = args.next().unwrap();
    let dump = match args.next().as_deref() {
        None => false,
        Some("dump") => true,
        _ => panic!("expected dump"),
    };
    assert!((1..=1_000_000).contains(&entities) && frames > 0 && args.next().is_none());
    let mut world = World::new();
    world.init_resource::<Actors>();
    world.insert_resource(Grid(vec![Bucket::default(); BUCKETS]));
    world.spawn_batch((0..entities).map(spawn));
    let mut schedule = Schedule::default();
    // Systems depend on each other. Only steering can use parallel iteration.
    schedule.set_executor_kind(ExecutorKind::SingleThreaded);
    let threads = match mode.as_str() {
        "serial" => {
            schedule.add_systems((prepare, scatter, resolve, steer::<false>).chain());
            1
        }
        "parallel" => {
            schedule.add_systems((prepare, scatter, resolve, steer::<true>).chain());
            ComputeTaskPool::get_or_init(TaskPool::default).thread_num()
        }
        _ => panic!("expected serial or parallel"),
    };
    schedule.initialize(&mut world).unwrap();
    let mut query = world.query::<(&Position, &Forward)>();
    let start = Instant::now();
    for _ in 0..frames {
        schedule.run(&mut world);
        if dump {
            for (p, v) in query.iter(&world) {
                println!("{} {} {} {} {} {}", p.0.x, p.0.y, p.0.z, v.0.x, v.0.y, v.0.z);
            }
        }
    }
    let elapsed = start.elapsed().as_nanos();
    if dump { return; }
    let sink: u64 = query.iter(&world).map(|(p, _)| {
        let a = p.0.abs();
        a.x as u64 * 31 + a.y as u64 * 17 + a.z as u64 * 13
    }).sum();
    println!(r#"{{"impl":"bevy_ecs","scenario":"boids_kaigen","mode":"{mode}","threads":{threads},"entities":{entities},"frames":{frames},"elapsed_ns":{elapsed},"sink":{sink}}}"#);
}
