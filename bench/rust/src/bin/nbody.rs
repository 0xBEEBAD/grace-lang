fn energy(x: &[f64; 5], y: &[f64; 5], z: &[f64; 5], vx: &[f64; 5], vy: &[f64; 5], vz: &[f64; 5], mass: &[f64; 5]) -> f64 {
    let mut e = 0.0;
    for i in 0..5 {
        e += 0.5 * mass[i] * (vx[i] * vx[i] + vy[i] * vy[i] + vz[i] * vz[i]);
        for j in (i + 1)..5 {
            let dx = x[i] - x[j];
            let dy = y[i] - y[j];
            let dz = z[i] - z[j];
            let dist = (dx * dx + dy * dy + dz * dz).sqrt();
            e -= (mass[i] * mass[j]) / dist;
        }
    }
    e
}

fn advance(x: &mut [f64; 5], y: &mut [f64; 5], z: &mut [f64; 5], vx: &mut [f64; 5], vy: &mut [f64; 5], vz: &mut [f64; 5], mass: &[f64; 5], dt: f64) {
    for i in 0..5 {
        let (xi, yi, zi) = (x[i], y[i], z[i]);
        let (mut vxi, mut vyi, mut vzi) = (vx[i], vy[i], vz[i]);
        let mi = mass[i];
        for j in (i + 1)..5 {
            let dx = xi - x[j];
            let dy = yi - y[j];
            let dz = zi - z[j];
            let d2 = dx * dx + dy * dy + dz * dz;
            let mag = dt / (d2 * d2.sqrt());
            let mj = mass[j];
            vxi -= dx * mj * mag;
            vyi -= dy * mj * mag;
            vzi -= dz * mj * mag;
            vx[j] += dx * mi * mag;
            vy[j] += dy * mi * mag;
            vz[j] += dz * mi * mag;
        }
        vx[i] = vxi;
        vy[i] = vyi;
        vz[i] = vzi;
    }
    for i in 0..5 {
        x[i] += dt * vx[i];
        y[i] += dt * vy[i];
        z[i] += dt * vz[i];
    }
}

fn main() {
    let pi = 3.141592653589793_f64;
    let solar_mass = 4.0 * pi * pi;
    let days_per_year = 365.24_f64;

    let mut x = [0.0, 4.84143144246472090e+00, 8.34336671824457987e+00, 1.28943695621391310e+01, 1.53796971148509165e+01];
    let mut y = [0.0, -1.16032004402742839e+00, 4.12479856412430479e+00, -1.51111514016986312e+01, -2.59193146099879641e+01];
    let mut z = [0.0, -1.03622044471123109e-01, -4.03523417114321381e-01, -2.23307578892655734e-01, 1.79258772950371181e-01];
    let mut vx = [
        0.0,
        1.66007664274403694e-03 * days_per_year,
        -2.76742510726862411e-03 * days_per_year,
        2.96460137564761618e-03 * days_per_year,
        2.68067772490389322e-03 * days_per_year,
    ];
    let mut vy = [
        0.0,
        7.69901118419740425e-03 * days_per_year,
        4.99852801234917238e-03 * days_per_year,
        2.37847173959480950e-03 * days_per_year,
        1.62824170038242295e-03 * days_per_year,
    ];
    let mut vz = [
        0.0,
        -6.90460016972063023e-05 * days_per_year,
        2.30417297573763929e-05 * days_per_year,
        -2.96589568540237556e-05 * days_per_year,
        -9.51592254519715870e-05 * days_per_year,
    ];
    let mass = [
        solar_mass,
        9.54791938424326609e-04 * solar_mass,
        2.85885980666130812e-04 * solar_mass,
        4.36624404335156298e-05 * solar_mass,
        5.15138902046611451e-05 * solar_mass,
    ];

    let (mut px, mut py, mut pz) = (0.0, 0.0, 0.0);
    for i in 0..5 {
        px += vx[i] * mass[i];
        py += vy[i] * mass[i];
        pz += vz[i] * mass[i];
    }
    vx[0] = -px / solar_mass;
    vy[0] = -py / solar_mass;
    vz[0] = -pz / solar_mass;

    let e0 = energy(&x, &y, &z, &vx, &vy, &vz, &mass);
    for _ in 0..5_000_000 {
        advance(&mut x, &mut y, &mut z, &mut vx, &mut vy, &mut vz, &mass, 0.01);
    }
    let e1 = energy(&x, &y, &z, &vx, &vy, &vz, &mass);

    let q0 = (e0 * 1_000_000_000.0 - 0.5) as i64;
    let q1 = (e1 * 1_000_000_000.0 - 0.5) as i64;
    println!("{}", q0 + q1);
}
