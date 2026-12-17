//! FITS TAN geometry with top-left image coordinates and position angle east of north.
pub type Vector = [f64; 3];

pub fn dot(a: Vector, b: Vector) -> f64 {
    a[0] * b[0] + a[1] * b[1] + a[2] * b[2]
}

pub fn unit(ra: f64, dec: f64) -> Vector {
    let (sa, ca) = ra.sin_cos();
    let (sd, cd) = dec.sin_cos();
    [cd * ca, cd * sa, sd]
}

pub fn spherical(v: Vector) -> (f64, f64) {
    (v[1].atan2(v[0]), v[2].atan2(v[0].hypot(v[1])))
}

pub fn position_angle(ra: f64, dec: f64, up_ra: f64, up_dec: f64) -> f64 {
    let delta = up_ra - ra;
    let east = delta.sin() * up_dec.cos();
    let north = dec.cos() * up_dec.sin() - dec.sin() * up_dec.cos() * delta.cos();
    east.atan2(north).to_degrees().rem_euclid(360.0)
}

#[derive(Clone, Copy, Debug)]
pub struct Field {
    pub ra: f64,
    pub dec: f64,
    pub fov: f64,
    pub rotation: f64,
    pub width: u32,
    pub height: u32,
}

impl Field {
    // FITS columns are right and up in the local (east, north) tangent plane.
    fn axes(self) -> [[f64; 2]; 2] {
        let (sin, cos) = self.rotation.to_radians().sin_cos();
        [[-cos, sin], [sin, cos]]
    }

    fn degrees_per_pixel(self) -> f64 {
        self.fov / f64::from(self.width)
    }

    pub fn fits_wcs(self) -> serde_json::Value {
        let [[a, b], [c, d]] = self.axes();
        let s = self.degrees_per_pixel();
        serde_json::json!({
            "NAXIS1": self.width, "NAXIS2": self.height,
            "CTYPE1": "RA---TAN", "CTYPE2": "DEC--TAN", "RADESYS": "ICRS",
            "CRVAL1": self.ra, "CRVAL2": self.dec,
            // FITS pixel centers start at one.
            "CRPIX1": (f64::from(self.width) + 1.0) / 2.0,
            "CRPIX2": (f64::from(self.height) + 1.0) / 2.0,
            "CD1_1": s * a, "CD1_2": s * b,
            "CD2_1": s * c, "CD2_2": s * d,
        })
    }

    pub fn projection(self) -> Projection {
        let ra = self.ra.to_radians();
        let dec = self.dec.to_radians();
        let east = [-ra.sin(), ra.cos(), 0.0];
        let north = [-dec.sin() * ra.cos(), -dec.sin() * ra.sin(), dec.cos()];
        let [[a, b], [c, d]] = self.axes();
        Projection {
            center: unit(ra, dec),
            right: std::array::from_fn(|i| a * east[i] + c * north[i]),
            down: std::array::from_fn(|i| -b * east[i] - d * north[i]),
            scale: self.degrees_per_pixel().to_radians(),
            cx: (f64::from(self.width) - 1.0) / 2.0,
            cy: (f64::from(self.height) - 1.0) / 2.0,
        }
    }
}

pub struct Projection {
    center: Vector,
    right: Vector,
    down: Vector,
    scale: f64,
    cx: f64,
    cy: f64,
}

impl Projection {
    pub fn ray(&self, x: f64, y: f64) -> Vector {
        let x = (x - self.cx) * self.scale;
        let y = (y - self.cy) * self.scale;
        std::array::from_fn(|i| self.center[i] + x * self.right[i] + y * self.down[i])
    }

    pub fn pixel(&self, v: Vector) -> Option<(f64, f64)> {
        let forward = dot(v, self.center);
        (forward > 0.0).then(|| {
            let scale = self.scale * forward;
            (
                dot(v, self.right) / scale + self.cx,
                dot(v, self.down) / scale + self.cy,
            )
        })
    }
}
