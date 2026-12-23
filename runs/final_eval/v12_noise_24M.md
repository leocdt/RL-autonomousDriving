## v12_noise_24M (runs/rl_v12_noise/final_24M.pt, 23.8 M de décisions)

| Scénario | Test : réussite | Test : infractions/100 km | Entraînement : réussite | Échecs (test) |
|---|---|---|---|---|
| routes_vides | 100.0% | 0.0 | 100.0% |  |
| feux_stops | 100.0% | 0.0 | 100.0% |  |
| pietons | 99.0% | 1.9 | 98.0% | ped_yield 1.0% |
| trafic | 100.0% | 0.0 | 100.0% |  |
| tout | 98.4% | 3.0 | 97.5% | ped_yield 1.6% |

Tout, par type de carte : ville 98.0%, campagne 99.0%.

Qualité : {"policy": "runs/rl_v12_noise/final_24M.pt", "overspeed_time": 0.0, "lane_dev_mean_m": 0.08767242729663849, "lane_dev_p99_m": 0.43525832891464233, "steer_rate_mean_rad_s": 0.040721043944358826, "jerk_mean_m_s3": 2.2397632816186754, "speed_moving_kmh": 30.62886619567871, "red_stop_dist_median_m": 10.4791259765625, "red_stop_dist_p10_p90": [2.6147308349609375, 17.498184204101562]}

runs/rl_v12_noise/final_24M.pt : arrêté au rouge à 2.9 / 3.5 / 4.6 m de la ligne (quantiles 10/50/90, n = 12101)
