cuda_tile.module @m {
  entry @qknorm_q_interleaved_d64_f32(%arg0: tile<ptr<f32>>, %arg1: tile<ptr<f32>>, %arg2: tile<ptr<f32>>, %arg3: tile<ptr<i32>>, %arg4: tile<ptr<f32>>) {
    %0 = make_token : token
    %1 = assume div_by<16>, %arg0 : tile<ptr<f32>>
    %2 = make_tensor_view %1, shape = [5, 8, 64], strides = [512, 64, 1] : tensor_view<5x8x64xf32, strides=[512, 64, 1]>
    %3 = make_partition_view %2 : partition_view<tile=(1x1x64), padding_value = zero, tensor_view<5x8x64xf32, strides=[512, 64, 1]>, dim_map=[0, 1, 2]>
    %4, %5, %6 = get_tile_block_id : tile<i32>
    %7, %8, %9 = get_tile_block_id : tile<i32>
    %10, %11, %12 = get_tile_block_id : tile<i32>
    %13, %14 = load_view_tko weak %3[%4, %8, %12] token=%0 : partition_view<tile=(1x1x64), padding_value = zero, tensor_view<5x8x64xf32, strides=[512, 64, 1]>, dim_map=[0, 1, 2]>, tile<i32> -> tile<1x1x64xf32>, token
    %15 = reshape %13 : tile<1x1x64xf32> -> tile<1x64xf32>
    %16 = constant <i32: 0> : tile<i32>
    %17 = assume div_by<16>, %arg1 : tile<ptr<f32>>
    %18 = offset %17, %16 : tile<ptr<f32>>, tile<i32> -> tile<ptr<f32>>
    %19 = make_tensor_view %18, shape = [1, 64], strides = [64, 1] : tensor_view<1x64xf32, strides=[64, 1]>
    %20 = make_partition_view %19 : partition_view<tile=(1x64), padding_value = zero, tensor_view<1x64xf32, strides=[64, 1]>, dim_map=[0, 1]>
    %21, %22 = load_view_tko weak %20[%16, %16] token=%0 : partition_view<tile=(1x64), padding_value = zero, tensor_view<1x64xf32, strides=[64, 1]>, dim_map=[0, 1]>, tile<i32> -> tile<1x64xf32>, token
    %23 = assume div_by<16>, %arg3 : tile<ptr<i32>>
    %24 = make_tensor_view %23, shape = [5], strides = [1] : tensor_view<5xi32, strides=[1]>
    %25 = make_partition_view %24 : partition_view<tile=(1), padding_value = zero, tensor_view<5xi32, strides=[1]>, dim_map=[0]>
    %26, %27 = load_view_tko weak %25[%4] token=%0 : partition_view<tile=(1), padding_value = zero, tensor_view<5xi32, strides=[1]>, dim_map=[0]>, tile<i32> -> tile<1xi32>, token
    %28 = reshape %26 : tile<1xi32> -> tile<i32>
    %29 = constant <i32: 127> : tile<i32>
    %30 = mini %28, %29 signed : tile<i32>
    %31 = constant <i32: 0> : tile<i32>
    %32 = maxi %31, %30 signed : tile<i32>
    %33 = constant <i32: 0> : tile<i32>
    %34 = assume div_by<16>, %arg2 : tile<ptr<f32>>
    %35 = offset %34, %33 : tile<ptr<f32>>, tile<i32> -> tile<ptr<f32>>
    %36 = make_tensor_view %35, shape = [128, 64], strides = [64, 1] : tensor_view<128x64xf32, strides=[64, 1]>
    %37 = make_partition_view %36 : partition_view<tile=(1x32), padding_value = zero, tensor_view<128x64xf32, strides=[64, 1]>, dim_map=[0, 1]>
    %38, %39 = load_view_tko weak %37[%32, %33] token=%0 : partition_view<tile=(1x32), padding_value = zero, tensor_view<128x64xf32, strides=[64, 1]>, dim_map=[0, 1]>, tile<i32> -> tile<1x32xf32>, token
    %40 = constant <i32: 1> : tile<i32>
    %41, %42 = load_view_tko weak %37[%32, %40] token=%0 : partition_view<tile=(1x32), padding_value = zero, tensor_view<128x64xf32, strides=[64, 1]>, dim_map=[0, 1]>, tile<i32> -> tile<1x32xf32>, token
    %43 = mulf %15, %15 rounding<nearest_even> : tile<1x64xf32>
    %44 = reduce %43 dim=1 identities=[0.0 : f32] : tile<1x64xf32> -> tile<1xf32> (%45: tile<f32>, %46: tile<f32>) {
      %47 = addf %45, %46 rounding<nearest_even> : tile<f32>
      yield %47 : tile<f32>
    }
    %48 = reshape %44 : tile<1xf32> -> tile<1x1xf32>
    %49 = constant <f32: 0.015625> : tile<1x1xf32>
    %50 = mulf %48, %49 rounding<nearest_even> : tile<1x1xf32>
    %51 = constant <f32: 9.999999974752427E-7> : tile<1x1xf32>
    %52 = addf %50, %51 rounding<nearest_even> : tile<1x1xf32>
    %53 = rsqrt %52 : tile<1x1xf32>
    %54 = constant <f32: 0.0> : tile<1x64xf32>
    %55 = addf %21, %54 rounding<nearest_even> : tile<1x64xf32>
    %56 = broadcast %53 : tile<1x1xf32> -> tile<1x64xf32>
    %57 = mulf %15, %56 rounding<nearest_even> : tile<1x64xf32>
    %58 = mulf %57, %55 rounding<nearest_even> : tile<1x64xf32>
    %59 = constant <i32: 0> : tile<i32>
    %60 = reshape %58 : tile<1x64xf32> -> tile<1x32x2xf32>
    %61 = extract %60[%59, %59, %59] : tile<1x32x2xf32> -> tile<1x32x1xf32>
    %62 = constant <i32: 1> : tile<i32>
    %63 = extract %60[%59, %59, %62] : tile<1x32x2xf32> -> tile<1x32x1xf32>
    %64 = reshape %38 : tile<1x32xf32> -> tile<1x32x1xf32>
    %65 = reshape %41 : tile<1x32xf32> -> tile<1x32x1xf32>
    %66 = mulf %61, %64 rounding<nearest_even> : tile<1x32x1xf32>
    %67 = mulf %63, %65 rounding<nearest_even> : tile<1x32x1xf32>
    %68 = subf %66, %67 rounding<nearest_even> : tile<1x32x1xf32>
    %69 = mulf %63, %64 rounding<nearest_even> : tile<1x32x1xf32>
    %70 = mulf %61, %65 rounding<nearest_even> : tile<1x32x1xf32>
    %71 = addf %69, %70 rounding<nearest_even> : tile<1x32x1xf32>
    %72 = cat %68, %71 dim = 2 : tile<1x32x1xf32>, tile<1x32x1xf32> -> tile<1x32x2xf32>
    %73 = reshape %72 : tile<1x32x2xf32> -> tile<1x64xf32>
    %74 = reshape %73 : tile<1x64xf32> -> tile<1x1x64xf32>
    %75 = assume div_by<16>, %arg4 : tile<ptr<f32>>
    %76 = make_tensor_view %75, shape = [5, 8, 64], strides = [512, 64, 1] : tensor_view<5x8x64xf32, strides=[512, 64, 1]>
    %77 = make_partition_view %76 : partition_view<tile=(1x1x64), padding_value = zero, tensor_view<5x8x64xf32, strides=[512, 64, 1]>, dim_map=[0, 1, 2]>
    %78 = store_view_tko weak %74, %77[%4, %8, %12] token=%0 : tile<1x1x64xf32>, partition_view<tile=(1x1x64), padding_value = zero, tensor_view<5x8x64xf32, strides=[512, 64, 1]>, dim_map=[0, 1, 2]>, tile<i32> -> token
    return
  }
}
