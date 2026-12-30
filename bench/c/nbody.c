#include <math.h>
#include <stdint.h>
#include <stdio.h>

static double energy(const double *x, const double *y, const double *z,
                     const double *vx, const double *vy, const double *vz,
                     const double *mass) {
    double e = 0.0;
    for (int i = 0; i < 5; i++) {
        e += 0.5 * mass[i] * (vx[i] * vx[i] + vy[i] * vy[i] + vz[i] * vz[i]);
        for (int j = i + 1; j < 5; j++) {
            double dx = x[i] - x[j];
            double dy = y[i] - y[j];
            double dz = z[i] - z[j];
            double dist = sqrt(dx * dx + dy * dy + dz * dz);
            e -= (mass[i] * mass[j]) / dist;
        }
    }
    return e;
}

static void advance(double *x, double *y, double *z,
                    double *vx, double *vy, double *vz,
                    const double *mass, double dt) {
    for (int i = 0; i < 5; i++) {
        double xi = x[i], yi = y[i], zi = z[i];
        double vxi = vx[i], vyi = vy[i], vzi = vz[i];
        double mi = mass[i];
        for (int j = i + 1; j < 5; j++) {
            double dx = xi - x[j];
            double dy = yi - y[j];
            double dz = zi - z[j];
            double d2 = dx * dx + dy * dy + dz * dz;
            double mag = dt / (d2 * sqrt(d2));
            double mj = mass[j];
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
    for (int i = 0; i < 5; i++) {
        x[i] += dt * vx[i];
        y[i] += dt * vy[i];
        z[i] += dt * vz[i];
    }
}

int main(void) {
    const double pi = 3.141592653589793;
    const double solar_mass = 4.0 * pi * pi;
    const double days_per_year = 365.24;

    double x[5] = {
        0.0,
        4.84143144246472090e+00,
        8.34336671824457987e+00,
        1.28943695621391310e+01,
        1.53796971148509165e+01,
    };
    double y[5] = {
        0.0,
        -1.16032004402742839e+00,
        4.12479856412430479e+00,
        -1.51111514016986312e+01,
        -2.59193146099879641e+01,
    };
    double z[5] = {
        0.0,
        -1.03622044471123109e-01,
        -4.03523417114321381e-01,
        -2.23307578892655734e-01,
        1.79258772950371181e-01,
    };
    double vx[5] = {
        0.0,
        1.66007664274403694e-03 * days_per_year,
        -2.76742510726862411e-03 * days_per_year,
        2.96460137564761618e-03 * days_per_year,
        2.68067772490389322e-03 * days_per_year,
    };
    double vy[5] = {
        0.0,
        7.69901118419740425e-03 * days_per_year,
        4.99852801234917238e-03 * days_per_year,
        2.37847173959480950e-03 * days_per_year,
        1.62824170038242295e-03 * days_per_year,
    };
    double vz[5] = {
        0.0,
        -6.90460016972063023e-05 * days_per_year,
        2.30417297573763929e-05 * days_per_year,
        -2.96589568540237556e-05 * days_per_year,
        -9.51592254519715870e-05 * days_per_year,
    };
    double mass[5] = {
        solar_mass,
        9.54791938424326609e-04 * solar_mass,
        2.85885980666130812e-04 * solar_mass,
        4.36624404335156298e-05 * solar_mass,
        5.15138902046611451e-05 * solar_mass,
    };

    double px = 0.0, py = 0.0, pz = 0.0;
    for (int i = 0; i < 5; i++) {
        px += vx[i] * mass[i];
        py += vy[i] * mass[i];
        pz += vz[i] * mass[i];
    }
    vx[0] = -px / solar_mass;
    vy[0] = -py / solar_mass;
    vz[0] = -pz / solar_mass;

    double e0 = energy(x, y, z, vx, vy, vz, mass);
    for (int s = 0; s < 5000000; s++) {
        advance(x, y, z, vx, vy, vz, mass, 0.01);
    }
    double e1 = energy(x, y, z, vx, vy, vz, mass);

    int64_t q0 = (int64_t)(e0 * 1000000000.0 - 0.5);
    int64_t q1 = (int64_t)(e1 * 1000000000.0 - 0.5);
    printf("%lld\n", (long long)(q0 + q1));
    return 0;
}
